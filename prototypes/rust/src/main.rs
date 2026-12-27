//! Prototype of the sandbox on the Docker API; see prototypes/SPEC.md.

mod check;
mod compose;
mod engine;
mod exec;
mod spec;

use std::path::PathBuf;
use std::time::Instant;

use clap::{Parser, ValueEnum};
use serde_json::json;

use spec::{Plan, Runtime, Transport};

/// Every error is one line of text: failed step, object, cause.
type Res<T> = Result<T, String>;

/// Adds the failed step and object to a library error.
trait At<T> {
    fn at(self, step: &str, object: &str) -> Res<T>;
}

impl<T, E: std::error::Error> At<T> for Result<T, E> {
    fn at(self, step: &str, object: &str) -> Res<T> {
        self.map_err(|e| {
            // hyper keeps the real cause (such as "No such file") in source()
            let mut text = format!("{step} {object}: {e}");
            let mut source = e.source();
            while let Some(cause) = source {
                text += &format!(": {cause}");
                source = cause.source();
            }
            text
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, ValueEnum)]
enum Command {
    Up,
    Check,
    Exec,
    Down,
    ComposeUp,
    ComposeDown,
}

#[derive(Debug, Parser)]
#[command(name = "sbxproto")]
struct Cli {
    command: Command,
    /// Project name, prefix of all object names [default: sbxproto]
    #[arg(long)]
    name: Option<String>,
    /// Docker runtime of proxy and agent [default: runc]
    #[arg(long)]
    runtime: Option<Runtime>,
    /// Runtime of the proxy only [default: value of --runtime]
    #[arg(long)]
    proxy_runtime: Option<Runtime>,
    /// Path from agent to proxy
    #[arg(long, default_value = "socket")]
    transport: Transport,
    /// Image of all containers
    #[arg(long, default_value = "ghcr.io/bugrasan/sbx-proxy:1")]
    image: String,
    /// Compose file, for compose-*
    #[arg(long)]
    file: Option<PathBuf>,
    /// Command for exec
    #[arg(last = true)]
    args: Vec<String>,
}

impl Cli {
    fn name(&self) -> &str {
        self.name.as_deref().unwrap_or("sbxproto")
    }

    /// Rules between flags that clap does not know.
    fn validate(&self) -> Res<()> {
        let compose = matches!(self.command, Command::ComposeUp | Command::ComposeDown);
        if !spec::valid_name(self.name()) {
            return Err(format!("flags --name: invalid name '{}'", self.name()));
        }
        if compose != self.file.is_some() {
            return Err("flags --file: needed for compose-*, and only there".into());
        }
        if (self.command == Command::Exec) == self.args.is_empty() {
            return Err("flags command: exec needs '-- <command>', others take none".into());
        }
        Ok(())
    }

    fn plan(&self) -> Res<Plan> {
        let runtime = self.runtime.unwrap_or(Runtime::Runc);
        let cwd = std::env::current_dir().at("read", "current directory")?;
        Ok(Plan {
            name: self.name().into(),
            runtime,
            proxy_runtime: self.proxy_runtime.unwrap_or(runtime),
            transport: self.transport,
            image: self.image.clone(),
            work_dir: cwd.join(format!("work-{}", self.name())),
        })
    }
}

async fn run(cli: Cli) -> Res<i32> {
    cli.validate()?;
    let start = Instant::now();
    match (cli.command, &cli.file) {
        (Command::ComposeUp, Some(file)) => {
            let services = compose::up(file, cli.name.as_deref(), cli.runtime)?;
            let ms = start.elapsed().as_millis() as u64;
            println!(
                "{}",
                json!({"step": "compose-up", "ms": ms, "services": services})
            );
            return Ok(0);
        }
        (Command::ComposeDown, Some(file)) => {
            let services = compose::down(file, cli.name.as_deref())?;
            let ms = start.elapsed().as_millis() as u64;
            println!(
                "{}",
                json!({"step": "compose-down", "ms": ms, "services": services})
            );
            return Ok(0);
        }
        _ => {}
    }

    let docker = engine::connect().await?;
    match cli.command {
        Command::Up => {
            engine::up(&docker, &cli.plan()?).await?;
            let ms = start.elapsed().as_millis() as u64;
            println!("{}", json!({"step": "up", "ms": ms}));
        }
        Command::Down => {
            let (left, errors) = engine::down(&docker, cli.name()).await?;
            let ms = start.elapsed().as_millis() as u64;
            println!("{}", json!({"step": "down", "ms": ms, "left": left}));
            if left > 0 {
                return Err(errors.join("\n"));
            }
        }
        Command::Check => return check::run(&docker, cli.name()).await,
        Command::Exec => {
            return exec::interactive(&docker, &spec::agent(cli.name()), &cli.args).await;
        }
        Command::ComposeUp | Command::ComposeDown => unreachable!("handled above"),
    }
    Ok(0)
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let cli = Cli::try_parse().unwrap_or_else(|e| {
        let _ = e.print();
        std::process::exit(if e.use_stderr() { 1 } else { 0 })
    });
    let code = run(cli).await.unwrap_or_else(|e| {
        eprintln!("sbxproto: {e}");
        1
    });
    // Not a return: the runtime would wait for the blocking read of stdin
    std::process::exit(code)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cli(args: &[&str]) -> Cli {
        Cli::try_parse_from([&["sbxproto"], args].concat()).unwrap()
    }

    #[test]
    fn proxy_runtime_follows_runtime() {
        let plan = cli(&["up"]).plan().unwrap();
        assert_eq!(
            (plan.runtime, plan.proxy_runtime),
            (Runtime::Runc, Runtime::Runc)
        );
        let plan = cli(&["up", "--runtime", "io.containerd.kata.v2"])
            .plan()
            .unwrap();
        assert_eq!(plan.proxy_runtime, Runtime::Kata);
        let plan = cli(&[
            "up",
            "--runtime",
            "io.containerd.kata.v2",
            "--proxy-runtime",
            "runc",
        ])
        .plan()
        .unwrap();
        assert_eq!(
            (plan.runtime, plan.proxy_runtime),
            (Runtime::Kata, Runtime::Runc)
        );
    }

    #[test]
    fn rejects_unknown_values() {
        for args in [["up", "--runtime", "runsc"], ["up", "--transport", "tcp"]] {
            assert!(Cli::try_parse_from([&["sbxproto"], &args[..]].concat()).is_err());
        }
    }

    #[test]
    fn flag_rules() {
        assert!(cli(&["up"]).validate().is_ok());
        assert!(cli(&["up", "--name", "../x"]).validate().is_err());
        assert!(cli(&["up", "--file", "f"]).validate().is_err());
        assert!(cli(&["compose-up"]).validate().is_err());
        assert!(cli(&["compose-up", "--file", "f"]).validate().is_ok());
        assert!(cli(&["exec"]).validate().is_err());
        assert!(cli(&["up", "--", "true"]).validate().is_err());
        let exec = cli(&["exec", "--name", "a", "--", "sh", "-c", "exit 7"]);
        assert!(exec.validate().is_ok());
        assert_eq!(exec.args, ["sh", "-c", "exit 7"]);
    }
}
