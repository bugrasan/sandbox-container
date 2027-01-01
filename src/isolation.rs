//! What separates a container from the host: the key isolation, the runtime of
//! Podman behind it, and the proof that a container really has it (AD-106)

use std::process::Command;

use crate::app::{App, prog};
use crate::container::{AGENT, PROXY, podman, podman_out};
use crate::error::{Error, Result, fail_hint};
use crate::sys;
use crate::ui::Message;

/// The name of gVisor as a runtime of Podman
const RUNSC: &str = "runsc";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Isolation {
    /// The default runtime of Podman: the kernel of the host
    Container,
    /// gVisor, a kernel of its own in a process without rights
    GVisor,
}

impl Isolation {
    /// The value of the key
    pub fn name(self) -> &'static str {
        match self {
            Isolation::Container => "container",
            Isolation::GVisor => "gvisor",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        let mut all = [Isolation::Container, Isolation::GVisor].into_iter();
        all.find(|i| i.name() == value)
    }

    /// The option of podman that chooses the runtime; none for the default one
    pub fn runtime(self) -> Option<String> {
        (self == Isolation::GVisor).then(|| format!("--runtime={RUNSC}"))
    }

    /// The isolation of a container whose runtime has this name
    pub fn of_runtime(name: &str) -> Self {
        match name {
            RUNSC => Isolation::GVisor,
            _ => Isolation::Container,
        }
    }

    /// The options of podman that start a container with this isolation. Podman does
    /// not store them: without rights, runsc can make no cgroup, and it would keep
    /// the changes to the root file system in an overlay that a stop deletes
    pub fn start_options(self) -> &'static [&'static str] {
        match self {
            Isolation::Container => &[],
            Isolation::GVisor => &[
                "--runtime-flag=ignore-cgroups",
                "--runtime-flag=overlay2=none",
            ],
        }
    }

    /// The arguments of podman that start or restart a container
    pub fn start_args<'a>(self, verb: &'a str, container: &'a str) -> Vec<&'a str> {
        let mut args = self.start_options().to_vec();
        args.extend([verb, container]);
        args
    }

    /// Whether Podman can start it again by itself: not without the options above
    pub fn restarts(self) -> bool {
        self.start_options().is_empty()
    }

    /// Whether a running container can join a network. In gVisor, Podman reports
    /// success and shows the address, but the container has no such interface
    pub fn joins_while_running(self) -> bool {
        self != Isolation::GVisor
    }

    /// Whether podman update can change the variables of the container. In gVisor it
    /// fails, and the container cannot start any more
    pub fn changes_env(self) -> bool {
        self != Isolation::GVisor
    }

    /// Whether podman cp sees the files of a running container
    pub fn copies_while_running(self) -> bool {
        self != Isolation::GVisor
    }

    /// Whether the program of the main process of a container proves the isolation
    fn is_proven_by(self, program: &str) -> bool {
        let name = sys::basename(program);
        match self {
            Isolation::Container => true,
            Isolation::GVisor => name.contains("gvisor") || name.contains(RUNSC),
        }
    }
}

/// The isolation of a container that exists, whatever the settings say now
pub fn isolation_of(container: &str) -> Result<Isolation> {
    let runtime = podman_out(
        [
            "inspect",
            "--type=container",
            "--format={{.OCIRuntime}}",
            container,
        ],
        &format!("cannot read the runtime of {container}"),
    )?;
    Ok(Isolation::of_runtime(runtime.trim()))
}

/// Starts a container with `verb`, start or restart, and proves its isolation
pub fn start(verb: &str, container: &str) -> Result<()> {
    let isolation = isolation_of(container)?;
    let args = isolation.start_args(verb, container);
    let started = podman_out(args, &format!("cannot {verb} {container}")).map(|_| ());
    match isolation {
        Isolation::Container => started,
        _ => stop_unless(
            container,
            started.and_then(|()| proof(container, isolation)),
        ),
    }
}

/// Proves the isolation of a container that runs
pub fn prove(container: &str) -> Result<()> {
    match isolation_of(container)? {
        Isolation::Container => Ok(()),
        isolation => stop_unless(container, proof(container, isolation)),
    }
}

/// Stops a container after any error, also a signal: nothing may run with less than
/// the user asked for, or without a proof
fn stop_unless(container: &str, proven: Result<()>) -> Result<()> {
    if proven.is_err()
        && let Err(Error::Fail { msg, .. }) = podman_out(
            ["stop", "--time=0", container],
            &format!("{container} runs without a proof of its isolation, and cannot be stopped"),
        )
    {
        return Err(fail_hint(
            msg,
            format!("end it with 'podman rm --force {container}'"),
        ));
    }
    proven
}

fn proof(container: &str, isolation: Isolation) -> Result<()> {
    let pid = podman_out(
        [
            "inspect",
            "--type=container",
            "--format={{.State.Pid}}",
            container,
        ],
        &format!("cannot read the process of {container}"),
    )?;
    let pid = pid.trim();
    if pid == "0" {
        return Err(fail_hint(
            format!("{container} ended right after its start"),
            format!("see 'podman logs {container}'"),
        ));
    }
    let program = std::fs::read_link(format!("{}/proc/{pid}/exe", sys::test_root()));
    let program = program.map(|p| p.to_string_lossy().into_owned());
    if program.is_ok_and(|p| isolation.is_proven_by(&p)) {
        return Ok(());
    }
    Err(fail_hint(
        format!(
            "{container} does not run in {}; it is stopped",
            isolation.name()
        ),
        format!("check the runtime with '{} doctor'", prog()),
    ))
}

/// What Podman says about the runtime: its version, or why it cannot be used
pub fn runtime_version(isolation: Isolation) -> Result<Option<String>> {
    let Some(runtime) = isolation.runtime() else {
        return Ok(None);
    };
    let mut c: Command = podman([runtime.as_str(), "info"]);
    c.arg("--format={{.Host.OCIRuntime.Name}}|{{.Host.OCIRuntime.Version}}");
    let o = sys::capture(c)?;
    let version = o.out.strip_prefix(&format!("{RUNSC}|"));
    Ok(version.filter(|_| o.code == 0).map(|v| {
        let first = v.lines().next().unwrap_or_default();
        first.rsplit(' ').next().unwrap_or_default().to_string()
    }))
}

impl App {
    /// The isolation that the settings ask for. Another value is an error and never
    /// the default, which is the weakest one
    pub fn isolation(&self, role: &str) -> Result<Isolation, Message> {
        let broken = format!("{role}.isolation");
        if let Some((file, _)) = self.broken.iter().find(|(_, id)| *id == broken) {
            return Err((
                format!("isolation for [{role}] in {file} cannot be used"),
                "correct it as the warning says; without it, a normal container would run".into(),
            ));
        }
        let value = self.setting(role, "isolation");
        Isolation::parse(&value).ok_or_else(|| {
            (
                format!("[{role}] isolation is '{value}'"),
                "use \"container\" or \"gvisor\"".into(),
            )
        })
    }

    /// Checks the values of both keys
    pub fn check_isolation(&mut self) -> Result<()> {
        for role in [AGENT, PROXY] {
            // config validate has a line for a wrong type already
            let id = format!("{role}.isolation");
            if self.ui.report && self.broken.iter().any(|(_, b)| *b == id) {
                continue;
            }
            match self.isolation(role) {
                Err((msg, hint)) => self.ui.problem(msg, hint)?,
                Ok(i) if i != Isolation::Container && sys::is_mac() => self.ui.problem(
                    format!("[{role}] isolation = \"{}\" works on Linux only", i.name()),
                    format!("remove isolation from [{role}]"),
                )?,
                Ok(_) => {}
            }
        }
        Ok(())
    }

    /// Checks that Podman finds the runtimes that the settings ask for, before any
    /// change
    pub fn check_runtimes(&mut self) -> Result<()> {
        self.check_isolation()?;
        let asked = [self.isolation(AGENT)?, self.isolation(PROXY)?];
        if asked.contains(&Isolation::GVisor) && runtime_version(Isolation::GVisor)?.is_none() {
            return Err(fail_hint(
                "podman does not find runsc, which isolation = \"gvisor\" needs",
                self.tool_fix(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_program_of_the_runtime_is_a_proof() {
        for (program, want) in [
            ("/usr/local/bin/gvisor-bin/gvisor_sentry", true),
            ("/usr/local/bin/runsc", true),
            ("/usr/local/bin/runsc (deleted)", true),
            ("/run/podman-init", false),
            ("/usr/local/bin/gvisor-bin/../sleep", false),
            ("", false),
        ] {
            assert_eq!(Isolation::GVisor.is_proven_by(program), want, "{program}");
        }
    }

    #[test]
    fn a_wrong_value_is_no_container() {
        assert_eq!(Isolation::parse("gvisor"), Some(Isolation::GVisor));
        for bad in ["", "gVisor", "runsc", "container "] {
            assert_eq!(Isolation::parse(bad), None, "{bad}");
        }
    }
}
