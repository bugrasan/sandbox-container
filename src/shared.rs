//! The proxy that all projects of the host user share (AD-103), and the key mode
//! that chooses between it and a proxy of the project's own

use std::collections::BTreeSet;
use std::fs::{DirBuilder, File, TryLockError};
use std::io::ErrorKind;
use std::net::Ipv4Addr;
use std::os::unix::fs::DirBuilderExt;
use std::time::Duration;

use crate::app::{App, file_value, prog};
use crate::config::{Files, KEYS, user_config_path};
use crate::container::{AGENT, Found, Owner, PROXY, ROLE, Spec, networks_of, podman_out};
use crate::error::{Error, IoContext, Result, fail_hint};
use crate::images::SharedImage;
use crate::isolation::{Isolation, isolation_of};
use crate::proxy::ProxyFiles;
use crate::sys;
use crate::ui::{Kind, Message, errln, wrap};

const DEDICATED: &str = "dedicated";

/// The owner of the shared proxy. The name has a dot, so no project can have it
pub fn owner() -> Owner {
    let root = sys::parent(&user_config_path());
    // the live tests must not touch the proxy that you use
    let test = sys::env("SBX_TEST_SHARED").filter(|_| cfg!(feature = "test-hooks"));
    Owner {
        name: test.unwrap_or_else(|| "sbxctr.shared".into()),
        files: format!("{root}/proxy"),
        root,
    }
}

/// The name of its container
pub fn name() -> String {
    owner().container(PROXY)
}

/// An image with its build date, if it is known
pub fn newer_text(image: &str, date: &str) -> String {
    match date {
        "" => image.into(),
        d => format!("{image} ({d})"),
    }
}

/// The shared proxy as Podman shows it
pub struct Shared {
    pub found: Found,
    pub isolation: Isolation,
    /// The projects whose networks it has joined
    pub projects: Vec<String>,
}

/// One command at a time may change the shared proxy, its networks, and its files.
/// It holds the lock until the agent runs, so that no other command stops the
/// proxy before. The system ends the lock with the file, also after a crash
pub struct SharedLock {
    _folder: File,
}

/// Why the shared proxy cannot stay as it is
const OTHER_ISOLATION: &str = "it has another isolation than the settings";
const NO_JOIN: &str = "it runs in gVisor and cannot join the network of a new agent";

fn must_be_new(why: &str) -> String {
    format!("The shared proxy must be made new, as {why}")
}

/// The error when the shared proxy has to be made new, and may not
pub fn not_renewed(why: &str, others: &[String]) -> Error {
    let hint = format!(
        "run '{} up --allow-proxy-restart' when that is fine, or set mode = \"dedicated\" in [proxy]",
        prog()
    );
    interrupts(why, others, hint)
}

fn interrupts(why: &str, others: &[String], hint: String) -> Error {
    let others = others.join(", ");
    let text = format!(
        "the shared proxy must be made new, as {why}; this would interrupt agents of other projects: {others}"
    );
    fail_hint(text, hint)
}

impl App {
    /// The owner of the proxy that the settings ask for
    pub fn proxy_owner(&self) -> Owner {
        match self.is_shared() {
            true => owner(),
            false => self.owner(),
        }
    }

    pub fn shared_proxy(&self) -> Result<Option<Shared>> {
        let Some(found) = self.containers(&owner())?.remove(PROXY) else {
            return Ok(None);
        };
        let end = format!(".{AGENT}");
        let read = networks_of(&name()).and_then(|n| Ok((n, isolation_of(&name())?)));
        let (networks, isolation) = match read {
            Ok(r) => r,
            // without the lock: another command has just removed it
            Err(_) if !self.containers(&owner())?.contains_key(PROXY) => return Ok(None),
            Err(e) => return Err(e),
        };
        let projects = networks
            .into_keys()
            .filter_map(|n| n.strip_suffix(&end).map(String::from));
        Ok(Some(Shared {
            found,
            isolation,
            projects: projects.collect(),
        }))
    }

    /// The shared proxy when this project is connected to it, whatever the settings
    /// say now
    pub fn joined_shared(&self) -> Result<Option<Shared>> {
        let shared = self.shared_proxy()?;
        Ok(shared.filter(|s| s.projects.contains(&self.name)))
    }

    /// The other projects whose agents run and use the shared proxy
    pub fn other_users(&self, shared: &Shared) -> Result<Vec<String>> {
        let out = podman_out(
            [
                "ps",
                "-a",
                &format!("--filter=label={ROLE}={AGENT}"),
                "--format={{.Names}}|{{.State}}",
            ],
            "cannot list the running agents",
        )?;
        // a paused one, or one between two restarts, still needs its proxy
        let idle = ["created", "configured", "exited", "stopped", "dead"];
        let running: BTreeSet<&str> = out
            .lines()
            .filter_map(|l| l.split_once('|'))
            .filter(|(_, state)| !idle.contains(state))
            .map(|(name, _)| name)
            .collect();
        let users = shared
            .projects
            .iter()
            .filter(|p| **p != self.name && running.contains(format!("{p}.{AGENT}").as_str()));
        Ok(users.cloned().collect())
    }

    /// Whether any agent uses the shared proxy now, and the other projects that do
    pub fn shared_users(&self) -> Result<(bool, Vec<String>)> {
        let Some(s) = self.shared_proxy()? else {
            return Ok((false, Vec::new()));
        };
        let others = self.other_users(&s)?;
        let own = s.projects.contains(&self.name) && self.is_running(AGENT)?;
        Ok((own || !others.is_empty(), others))
    }

    /// Waits for other commands that change the shared proxy
    pub fn lock_shared(&mut self) -> Result<SharedLock> {
        let dir = owner().files;
        sys::mkdir(&sys::parent(&dir))?;
        match DirBuilder::new().mode(0o700).create(&dir) {
            Err(e) if e.kind() == ErrorKind::AlreadyExists => {}
            r => r.or_fail(format!("cannot create {dir}"))?,
        }
        let folder = File::open(&dir).or_fail(format!("cannot open {dir}"))?;
        loop {
            match folder.try_lock() {
                Ok(()) => return Ok(SharedLock { _folder: folder }),
                Err(TryLockError::WouldBlock) => {
                    let details = "for another command that changes it";
                    self.ui.working(&name(), "Waiting", details);
                    sys::sleep(1)?;
                }
                Err(TryLockError::Error(e)) => {
                    return Err(e).or_fail(format!("cannot lock {dir}"));
                }
            }
        }
    }

    /// The networks that a new shared proxy joins in place of the old one
    pub fn shared_networks(&self, old: &Shared) -> Result<Vec<(String, Ipv4Addr)>> {
        let projects = old.projects.iter();
        projects
            .map(|p| {
                let at = self.checked_network(p, AGENT)?;
                Ok((format!("{p}.{AGENT}"), at.proxy))
            })
            .collect()
    }

    /// IM-17: when this up will start the shared proxy, asks to pull a newer image,
    /// as that interrupts nobody. A failed check, for example without internet, is
    /// no reason to stop
    pub fn offer_shared_image(&mut self) -> Result<()> {
        if self.shared_proxy()?.is_some_and(|s| s.found.running) {
            return Ok(());
        }
        let limit = Some(Duration::from_secs(10));
        let (image, date) = match self.check_shared_image("", limit) {
            Ok(SharedImage::Newer(image, date)) => (image, date),
            Ok(_) | Err(Error::Fail { .. }) => return Ok(()),
            Err(e) => return Err(e),
        };
        let text = newer_text(&image, &date);
        if self.rt.allow_proxy_pull {
            return self.pull_image(&image);
        }
        if !sys::stdin_is_tty() {
            let hint = format!("run '{} update --images'", prog());
            self.ui.line(Kind::Warn, PROXY, "Outdated", &text, &hint);
            return Ok(());
        }
        self.ui.close_work();
        errln(&wrap(
            &format!("There is a newer image for the shared proxy: {text}"),
            self.ui.columns(),
            0,
            false,
        ));
        if self.ui.confirm("Pull it now? [y/N] ")? {
            self.pull_image(&image)?;
        }
        Ok(())
    }

    /// Whether the proxy of `spec` runs with other settings, and may be made new
    /// although agents of other projects use it. Asks only for them. The answer
    /// can take long, so this comes before the lock
    pub fn ask_renewal(&mut self, spec: &Spec, files: &ProxyFiles) -> Result<bool> {
        let Some(old) = self.shared_proxy()? else {
            return Ok(false);
        };
        let unfit = self.unfit(spec, &old);
        if unfit.is_none() && spec.is_up_to_date(&old.found, files) {
            return Ok(false);
        }
        let others = self.other_users(&old)?;
        if others.is_empty() {
            return Ok(false);
        }
        let mut yes = false;
        if sys::stdin_is_tty() {
            let why = match unfit {
                Some(why) => must_be_new(why),
                None => "The settings of the shared proxy have changed".into(),
            };
            yes = self.ask_interruption(&why, &others)?;
        }
        match unfit {
            Some(why) if !yes => Err(not_renewed(why, &others)),
            _ => Ok(yes),
        }
    }

    /// The question before a proxy is made new that agents use
    pub fn ask_interruption(&mut self, why: &str, projects: &[String]) -> Result<bool> {
        let text = format!(
            "{why}. Making it new interrupts the agents of these projects for a short time: {}",
            projects.join(", ")
        );
        self.ui.close_work();
        errln(&wrap(&text, self.ui.columns(), 0, false));
        self.ui.confirm("Do it now? [y/N] ")
    }

    /// Why this project cannot use the shared proxy as it is, so that up cannot go on
    /// with the old one. In gVisor, it joins a network only at its start
    pub fn unfit(&self, spec: &Spec, old: &Shared) -> Option<&'static str> {
        if old.isolation != spec.isolation {
            return Some(OTHER_ISOLATION);
        }
        let later = spec.isolation.joins_while_running();
        (!later && !old.projects.contains(&self.name)).then_some(NO_JOIN)
    }

    /// Whether the up that follows a down has to make the shared proxy new while
    /// others use it. Asks before the down, as the sandbox would stay away after a "no"
    pub fn ask_before_down(&mut self) -> Result<bool> {
        if !self.is_shared() {
            return Ok(false);
        }
        let Some(old) = self.shared_proxy()? else {
            return Ok(false);
        };
        let others = self.other_users(&old)?;
        if others.is_empty() {
            return Ok(false);
        }
        let wanted = self.isolation(PROXY)?;
        let why = match old.isolation == wanted {
            false => OTHER_ISOLATION,
            true if !wanted.joins_while_running() => NO_JOIN,
            true => return Ok(false),
        };
        if sys::stdin_is_tty() && self.ask_interruption(&must_be_new(why), &others)? {
            return Ok(true);
        }
        Err(interrupts(
            why,
            &others,
            "run the command in a terminal and answer with yes, or when the other agents have stopped".into(),
        ))
    }

    /// Names the projects whose agents lose their connections to the shared proxy
    pub fn say_interrupted(&mut self, others: &[String]) {
        let text = format!("for a short time, those of {}", others.join(", "));
        self.ui.line(Kind::Warn, "agents", "Interrupted", &text, "");
    }

    /// The warning when the shared proxy keeps its old settings
    pub fn warn_old_proxy(&mut self, others: &[String]) {
        self.ui.warn(
            format!(
                "the shared proxy still uses its old settings, because agents of other projects run: {}",
                others.join(", ")
            ),
            format!(
                "when an interruption is fine, run '{0} up --allow-proxy-restart' or '{0} proxy-restart'",
                prog()
            ),
        );
    }

    /// Ends the use of the shared proxy by this project, whose agent does not run
    /// any more, and with `leave` also the connection. Without a running agent the
    /// proxy stops, and without a connected project it goes
    pub fn release_shared(&mut self, leave: bool, timeout: Option<u64>) -> Result<()> {
        if !self.is_shared() && self.joined_shared()?.is_none() {
            return Ok(());
        }
        let _lock = self.lock_shared()?;
        let name = name();
        // one that a signal left is in the networks too, and would keep them
        self.remove_unchecked(&name)?;
        let Some(mut shared) = self.shared_proxy()? else {
            self.remove_credential_volumes(&owner(), None)?;
            return self.remove_networks(&owner());
        };
        if leave && shared.projects.contains(&self.name) {
            self.leave(&name, &self.container(AGENT))?;
            shared.projects.retain(|p| *p != self.name);
        }
        if shared.projects.is_empty() {
            self.remove(&name, timeout)?;
            self.remove_credential_volumes(&owner(), None)?;
            return self.remove_networks(&owner());
        }
        let others = self.other_users(&shared)?;
        if !others.is_empty() {
            let text = format!("used by {}", others.join(", "));
            self.ui.line(Kind::Skip, &name, "Kept", &text, "");
            return Ok(());
        }
        // also one that Podman lists as exited: it can be between two restarts
        self.stop_one(&name, timeout)?;
        if shared.found.running {
            self.ui.ok(&name, "Stopped", "");
        }
        Ok(())
    }

    /// Whether the project uses the shared proxy
    pub fn is_shared(&self) -> bool {
        self.setting("proxy", "mode") != DEDICATED
    }

    /// The settings of the shared proxy come from the user file only: else the
    /// projects would change it in turns, and one could open it for all
    pub fn check_mode(&mut self) -> Result<()> {
        // config validate has a line for it already
        let broken = self.broken.iter().find(|(_, id)| id == "proxy.mode");
        if let Some((file, _)) = broken.filter(|_| !self.ui.report) {
            let msg = format!("mode for [proxy] in {file} cannot be used");
            return self.ui.problem(
                msg,
                "correct it as the warning says; without it, the project would use the shared proxy",
            );
        }
        let mode = self.setting("proxy", "mode");
        if mode == DEDICATED {
            return Ok(());
        }
        if mode != "shared" {
            return self.ui.problem(
                format!("[proxy] mode is '{mode}'"),
                "use \"shared\" or \"dedicated\"",
            );
        }
        let (project, user) = (self.project_file(), user_config_path());
        let own = format!("set mode = \"dedicated\" in [proxy] of {project}");
        let mut all: Vec<Message> = Vec::new();
        for k in KEYS {
            // what only the user file can have cannot come from a project
            if !k.section.starts_with("proxy") || k.name == "mode" || k.files == Files::User {
                continue;
            }
            let id = format!("{}.{}", k.section, k.name);
            if let Some(var) = k.env_name().filter(|v| sys::env(v).is_some()) {
                all.push((
                    format!("{var} cannot change the shared proxy"),
                    format!("unset it, or {own}"),
                ));
            }
            let broken = |(f, i): &(String, String)| *f == project && *i == id;
            if file_value(&self.project, &id).is_some() || self.broken.iter().any(broken) {
                let other = match k.name {
                    "build" => "use an image".into(),
                    _ => format!("move {} to {user}", k.name),
                };
                all.push((
                    format!(
                        "{} in [{}] of {project} cannot change the shared proxy",
                        k.name, k.section
                    ),
                    format!("{own}, or {other}"),
                ));
            } else if k.name == "build" && file_value(&self.user, &id).is_some() {
                all.push((
                    format!("build in [proxy] of {user} is not possible for the shared proxy"),
                    format!("remove it, or {own}"),
                ));
            }
        }
        self.ui.problems(&all)
    }
}
