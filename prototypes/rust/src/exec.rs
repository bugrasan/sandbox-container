//! Runs commands in a container: captured for the checks, forwarded for `exec`.

use std::future::pending;
use std::io::{IsTerminal, Write, stderr, stdin, stdout};
use std::pin::Pin;
use std::time::Duration;

use bollard::Docker;
use bollard::container::LogOutput;
use bollard::errors::Error;
use bollard::exec::{ResizeExecOptions, StartExecOptions, StartExecResults};
use bollard::models::ExecConfig;
use futures_util::{Stream, StreamExt};
use rustix::termios::{OptionalActions, Termios, tcgetattr, tcgetwinsize, tcsetattr};
use tokio::io::{AsyncWrite, AsyncWriteExt};
use tokio::signal::unix::{SignalKind, signal};

use crate::{At, Res};

const LIMIT: Duration = Duration::from_secs(20);

/// Rows and columns of a terminal.
pub type Size = (u16, u16);

struct Exec {
    id: String,
    output: Pin<Box<dyn Stream<Item = Result<LogOutput, Error>> + Send>>,
    input: Pin<Box<dyn AsyncWrite + Send>>,
}

/// Starts a command with stdin attached, and with a TTY when `tty` has a size.
async fn start(docker: &Docker, container: &str, cmd: &[String], tty: Option<Size>) -> Res<Exec> {
    let config = ExecConfig {
        attach_stdin: Some(true),
        attach_stdout: Some(true),
        attach_stderr: Some(true),
        tty: Some(tty.is_some()),
        console_size: tty.map(|(rows, columns)| vec![rows.into(), columns.into()]),
        cmd: Some(cmd.to_vec()),
        ..Default::default()
    };
    let id = docker
        .create_exec(container, config)
        .await
        .at("create exec in", container)?
        .id;
    let options = StartExecOptions {
        tty: tty.is_some(),
        ..Default::default()
    };
    match docker.start_exec(&id, Some(options)).await {
        Ok(StartExecResults::Attached { output, input }) => Ok(Exec { id, output, input }),
        Ok(StartExecResults::Detached) => Err(format!("start exec in {container}: detached")),
        Err(e) => Err(e).at("start exec in", container),
    }
}

async fn resize(docker: &Docker, id: &str, (height, width): Size) -> Result<(), Error> {
    docker
        .resize_exec(id, ResizeExecOptions { height, width })
        .await
}

/// The output can end shortly before the engine knows the exit code.
async fn exit_code(docker: &Docker, id: &str) -> Res<i64> {
    loop {
        let state = docker.inspect_exec(id).await.at("inspect exec", id)?;
        if let (Some(false), Some(code)) = (state.running, state.exit_code) {
            return Ok(code);
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
}

#[derive(Debug, Default)]
pub struct Output {
    pub stdout: String,
    pub stderr: String,
    pub code: i64,
}

/// Runs a command and captures its output, for at most 20 s.
/// `input` is sent and closed; without it, stdin stays open and silent.
pub async fn capture(
    docker: &Docker,
    container: &str,
    cmd: &[&str],
    input: Option<&[u8]>,
    tty: Option<Size>,
) -> Res<Output> {
    let cmd: Vec<String> = cmd.iter().map(|s| s.to_string()).collect();
    let run = async {
        let mut exec = start(docker, container, &cmd, tty).await?;
        if let Some(size) = tty {
            // Again after the start, for runtimes that ignore the first size.
            // It fails when the command has ended already.
            let _ = resize(docker, &exec.id, size).await;
        }
        let feed = async {
            if let Some(bytes) = input {
                // A command may end without reading all of its input
                let _ = exec.input.write_all(bytes).await;
                let _ = exec.input.shutdown().await;
            }
            pending::<()>().await
        };
        let read = async {
            let (mut out, mut err) = (Vec::new(), Vec::new());
            while let Some(frame) = exec.output.next().await {
                match frame.at("read output of exec in", container)? {
                    LogOutput::StdErr { message } => err.extend_from_slice(&message),
                    other => out.extend_from_slice(&other.into_bytes()),
                }
            }
            Ok::<_, String>((out, err))
        };
        let (out, err) = tokio::select! {
            result = read => result?,
            () = feed => unreachable!("feed never ends"),
        };
        Ok(Output {
            stdout: String::from_utf8_lossy(&out).into(),
            stderr: String::from_utf8_lossy(&err).into(),
            code: exit_code(docker, &exec.id).await?,
        })
    };
    tokio::time::timeout(LIMIT, run)
        .await
        .unwrap_or_else(|_| Err(format!("exec in {container}: timeout after {LIMIT:?}")))
}

/// Raw mode of the terminal on stdin, restored on drop.
struct RawMode(Termios);

impl RawMode {
    fn enable() -> Res<Self> {
        let saved = tcgetattr(stdin()).at("read mode of", "terminal")?;
        let mut raw = saved.clone();
        raw.make_raw();
        tcsetattr(stdin(), OptionalActions::Now, &raw).at("set mode of", "terminal")?;
        Ok(Self(saved))
    }
}

impl Drop for RawMode {
    fn drop(&mut self) {
        let _ = tcsetattr(stdin(), OptionalActions::Now, &self.0);
    }
}

fn terminal_size() -> Res<Size> {
    let size = tcgetwinsize(stdin()).at("read size of", "terminal")?;
    Ok((size.ws_row, size.ws_col))
}

/// Runs a command with the stdin, stdout, and stderr of this process.
pub async fn interactive(docker: &Docker, container: &str, cmd: &[String]) -> Res<i32> {
    let tty = stdin().is_terminal();
    let size = if tty { Some(terminal_size()?) } else { None };
    let mut resized = signal(SignalKind::window_change()).at("listen for", "SIGWINCH")?;
    let mut exec = start(docker, container, cmd, size).await?;
    let _raw = if tty { Some(RawMode::enable()?) } else { None };

    let feed = async {
        let _ = tokio::io::copy(&mut tokio::io::stdin(), &mut exec.input).await;
        let _ = exec.input.shutdown().await;
        pending::<()>().await
    };
    let follow_size = async {
        if let Some(size) = size {
            let _ = resize(docker, &exec.id, size).await;
        }
        while tty && resized.recv().await.is_some() {
            if let Ok(size) = terminal_size() {
                let _ = resize(docker, &exec.id, size).await;
            }
        }
        pending::<()>().await
    };
    let print = async {
        while let Some(frame) = exec.output.next().await {
            match frame.at("read output of exec in", container)? {
                LogOutput::StdErr { message } => stderr().write_all(&message),
                other => stdout()
                    .write_all(&other.into_bytes())
                    .and_then(|()| stdout().flush()),
            }
            .at("write output of exec in", container)?;
        }
        Ok::<_, String>(())
    };
    tokio::select! {
        result = print => result?,
        () = feed => unreachable!("feed never ends"),
        () = follow_size => unreachable!("follow_size never ends"),
    }
    Ok(exit_code(docker, &exec.id).await? as i32)
}
