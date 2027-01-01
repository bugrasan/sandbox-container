//! What separates a container from the host: the key isolation, the runtime of
//! Podman behind it, and the proof that a container really has it (AD-106, AD-107)

use std::time::Duration;

use crate::app::{App, prog};
use crate::container::{AGENT, PROXY, podman, podman_out};
use crate::error::{Error, Result, fail_hint, reason};
use crate::sys;
use crate::ui::Message;

/// The names of gVisor and of crun with libkrun as runtimes of Podman
const RUNSC: &str = "runsc";
const KRUN: &str = "krun";
/// The lowest version of crun: older ones ignore the settings of the VM, map the way to
/// the host into passt (until 1.28), or open files that the agent can write (until 1.30)
const KRUN_MIN: &str = "1.31";
/// Where crun looks for it, whatever PATH says
const PASST: &str = "/usr/bin/passt";
const KVM: &str = "/dev/kvm";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Isolation {
    /// The default runtime of Podman: the kernel of the host
    Container,
    /// gVisor, a kernel of its own in a process without rights
    GVisor,
    /// A virtual machine with a Linux kernel of its own, through libkrun and KVM
    MicroVm,
}

/// A program or device that an isolation needs, with its version or what is wrong
pub struct Need {
    pub name: &'static str,
    pub state: std::result::Result<String, Message>,
}

impl Isolation {
    const ALL: [Isolation; 3] = [Isolation::Container, Isolation::GVisor, Isolation::MicroVm];

    /// The value of the key
    pub fn name(self) -> &'static str {
        match self {
            Isolation::Container => "container",
            Isolation::GVisor => "gvisor",
            Isolation::MicroVm => "microvm",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|i| i.name() == value)
    }

    fn runtime_name(self) -> Option<&'static str> {
        match self {
            Isolation::Container => None,
            Isolation::GVisor => Some(RUNSC),
            Isolation::MicroVm => Some(KRUN),
        }
    }

    /// The option of podman that chooses the runtime; none for the default one
    pub fn runtime(self) -> Option<String> {
        self.runtime_name().map(|r| format!("--runtime={r}"))
    }

    /// The isolation of a container whose runtime has this name
    pub fn of_runtime(name: &str) -> Self {
        let mut all = Self::ALL.into_iter();
        all.find(|i| i.runtime_name() == Some(name))
            .unwrap_or(Isolation::Container)
    }

    /// The options of podman that start a container with this isolation. Podman does
    /// not store them: without rights, runsc can make no cgroup, and it would keep
    /// the changes to the root file system in an overlay that a stop deletes
    pub fn start_options(self) -> &'static [&'static str] {
        match self {
            Isolation::GVisor => &[
                "--runtime-flag=ignore-cgroups",
                "--runtime-flag=overlay2=none",
            ],
            Isolation::Container | Isolation::MicroVm => &[],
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
    /// fails, and the container cannot start any more; the one shell of a microVM
    /// would not see it
    pub fn changes_env(self) -> bool {
        self == Isolation::Container
    }

    /// Whether podman cp sees the files of a running container
    pub fn copies_while_running(self) -> bool {
        self != Isolation::GVisor
    }

    /// Whether podman exec works: crun has none for a microVM
    pub fn has_exec(self) -> bool {
        self != Isolation::MicroVm
    }

    /// The user of the proxy in the archive for its volume, as Podman counts users.
    /// Only who is you on the host can open /dev/kvm, and that is user 0 there
    pub fn proxy_id(self) -> u64 {
        match self {
            Isolation::MicroVm => 0,
            Isolation::Container | Isolation::GVisor => 13,
        }
    }

    /// Whether the main process of a container proves the isolation: its program for
    /// gVisor, and its virtual machine for a microVM
    fn is_proven_by(self, process: &str) -> bool {
        let link = |p: String| {
            let to = std::fs::read_link(p).unwrap_or_default();
            to.to_string_lossy().into_owned()
        };
        match self {
            Isolation::Container => true,
            Isolation::GVisor => is_gvisor(&link(format!("{process}/exe"))),
            Isolation::MicroVm => {
                let fds = format!("{process}/fd");
                let mut fds = sys::names(&fds).into_iter().map(|n| format!("{fds}/{n}"));
                fds.any(|f| link(f) == "anon_inode:kvm-vm")
            }
        }
    }

    /// What must be on this host
    pub fn needs(self) -> Result<Vec<Need>> {
        let root = sys::test_root();
        let mut all = Vec::new();
        if let Some(name) = self.runtime_name() {
            all.push(Need {
                name,
                state: runtime_state(name)?,
            });
        }
        if self == Isolation::MicroVm {
            let state = kvm_problem(&format!("{root}{KVM}")).map_or_else(
                || Ok(String::new()),
                |why| {
                    let hint = "turn on virtualization, and make your user the owner with a udev rule (INSTRUCTIONS.md, \"microVM\")";
                    Err((why, hint.into()))
                },
            );
            all.push(Need { name: KVM, state });
            all.push(Need {
                name: PASST,
                state: match sys::is_file(format!("{root}{PASST}")) {
                    true => Ok(String::new()),
                    false => Err(("there is no such file".into(), sys::install_fix("passt"))),
                },
            });
        }
        Ok(all)
    }
}

/// Why a container of this user cannot open /dev/kvm. It has the user and the main group
/// of this process, but none of its other groups
fn kvm_problem(path: &str) -> Option<String> {
    use std::os::unix::fs::MetadataExt;
    let open = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(path);
    let about = match open.and_then(|f| f.metadata()) {
        Ok(m) => m,
        Err(e) => return Some(format!("you cannot open it: {}", reason(&e))),
    };
    let own = about.uid() == rustix::process::geteuid().as_raw()
        || about.gid() == rustix::process::getegid().as_raw()
        || about.mode() & 0o006 == 0o006;
    let groups = rustix::process::getgroups().unwrap_or_default();
    let by_group = groups.iter().any(|g| g.as_raw() == about.gid());
    (!own && by_group)
        .then(|| "you can open it only through a group, which a container does not get".into())
}

fn is_gvisor(program: &str) -> bool {
    let name = sys::basename(program);
    name.contains("gvisor") || name.contains(RUNSC)
}

/// The version of a runtime as Podman finds it, or why it cannot be used
fn runtime_state(name: &str) -> Result<std::result::Result<String, Message>> {
    let mut c = podman([format!("--runtime={name}").as_str(), "info"]);
    c.arg("--format={{.Host.OCIRuntime.Name}}|{{.Host.OCIRuntime.Version}}");
    let o = sys::capture(c)?;
    let version = o.out.strip_prefix(&format!("{name}|"));
    let Some(version) = version.filter(|_| o.code == 0) else {
        let hint = match name {
            RUNSC => "install gVisor, with runsc in /usr/local/bin",
            _ => "install crun with libkrun, as krun in /usr/local/bin",
        };
        return Ok(Err(("podman does not find it".into(), hint.into())));
    };
    if name == KRUN && !version.contains("+LIBKRUN") {
        let hint = "build crun with libkrun, or install a package that has it";
        return Ok(Err(("it was built without libkrun".into(), hint.into())));
    }
    let first = version.lines().next().unwrap_or_default();
    let version = first.rsplit(' ').next().unwrap_or_default();
    if name == KRUN && !sys::version_ge(version, KRUN_MIN) {
        let why = format!("crun {version} is too old");
        return Ok(Err((
            why,
            format!("install crun {KRUN_MIN} or later, built with libkrun"),
        )));
    }
    Ok(Ok(version.into()))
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
    let process = format!("{}/proc/{pid}", sys::test_root());
    // a virtual machine is there only a moment after the start
    for _ in 0..30 {
        if isolation.is_proven_by(&process) {
            return Ok(());
        }
        if isolation != Isolation::MicroVm {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    Err(fail_hint(
        format!(
            "{container} does not run in {}; it is stopped",
            isolation.name()
        ),
        format!("check the runtime with '{} doctor'", prog()),
    ))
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
                "use \"container\", \"gvisor\", or \"microvm\"".into(),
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
            if let Err((msg, hint)) = self.vm_size(role) {
                self.ui.problem(msg, hint)?;
            }
        }
        Ok(())
    }

    /// Checks that Podman finds the runtimes that the settings ask for, before any
    /// change
    pub fn check_runtimes(&mut self) -> Result<()> {
        self.check_isolation()?;
        let (agent, proxy) = (self.isolation(AGENT)?, self.isolation(PROXY)?);
        let mut needs = agent.needs()?;
        if proxy != agent {
            needs.extend(proxy.needs()?);
        }
        self.fail_without(needs, agent, proxy)
    }

    /// The same for the proxy alone
    pub fn check_proxy_runtime(&self) -> Result<()> {
        let proxy = self.isolation(PROXY)?;
        self.fail_without(proxy.needs()?, proxy, proxy)
    }

    fn fail_without(&self, needs: Vec<Need>, agent: Isolation, proxy: Isolation) -> Result<()> {
        for n in needs {
            if let Err((why, hint)) = n.state {
                let of = match proxy.needs()?.iter().any(|p| p.name == n.name) {
                    true => proxy,
                    false => agent,
                };
                return Err(fail_hint(
                    format!(
                        "{}, which isolation = \"{}\" needs, cannot be used: {why}",
                        n.name,
                        of.name()
                    ),
                    hint,
                ));
            }
        }
        Ok(())
    }

    /// The CPUs and the memory in MiB of a microVM
    pub fn vm_size(&self, role: &str) -> Result<(u64, u64), Message> {
        let number = |key: &str, low: u64, high: u64, unit: &str| {
            let v = self.setting(role, key);
            sys::in_range(&v, low, high).ok_or_else(|| {
                (
                    format!("[{role}] {key} '{v}' is invalid"),
                    format!("use {unit} from {low} to {high}"),
                )
            })
        };
        Ok((
            number("vm_cpus", 1, 64, "a number of CPUs")?,
            number("vm_memory", 256, 1_048_576, "MiB")?,
        ))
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
            assert_eq!(is_gvisor(program), want, "{program}");
        }
    }

    #[test]
    fn a_wrong_value_is_no_container() {
        for i in Isolation::ALL {
            assert_eq!(Isolation::parse(i.name()), Some(i));
            assert_eq!(Isolation::of_runtime(i.runtime_name().unwrap_or("crun")), i);
        }
        for bad in ["", "gVisor", "runsc", "krun", "container "] {
            assert_eq!(Isolation::parse(bad), None, "{bad}");
        }
    }
}
