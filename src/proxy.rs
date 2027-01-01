//! The files of the proxy that the user can set (AD-99): the allowed hosts, and a
//! Squid file of their own. Without the second, that of the proxy image applies

use crate::app::{App, agent_folder, file_value, prog};
use crate::config::{Values, find_key, user_config_path};
use crate::container::{Bind, Owner, PROXY, Spec};
use crate::credentials::Credentials;
use crate::error::{IoContext, Result, fail_hint};
use crate::hosts;
use crate::sys::{self, real, within};
use crate::ui::{Message, errln};

/// Where the file of the image reads the allowed hosts
const HOSTS_TARGET: &str = "/config/allowed-hosts";
/// The files that sbxctr makes for Squid, in the folder of the owner. The second is
/// a copy of squid_file: a restart of the proxy reads the mounted files again, and
/// must not find an edit that nobody checked
const HOSTS_FILE: &str = "allowed-hosts";
/// The hosts that need a credential (AD-102)
const CREDENTIAL_HOSTS_TARGET: &str = "/config/credential-hosts";
const CREDENTIAL_HOSTS_FILE: &str = "credential-hosts";
const SQUID_FILE: &str = "squid-in-use.conf";
/// The file of the image that decides whether the proxy is open, and what opens it
const MODE_TARGET: &str = "/config/mode.conf";
const MODE_FILE: &str = "mode.conf";
const OPEN_MODE: &str = "acl open any-of all\n";

/// Whether the agent reaches all public hosts (AD-112)
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Open {
    #[default]
    No,
    /// With allow_all_hosts
    Always,
    /// With 'proxy-restart --allow-all-hosts'
    UntilStop,
}

impl Open {
    /// The value of the label of the container
    pub fn label(self) -> &'static str {
        match self {
            Open::No => "",
            Open::Always => "always",
            Open::UntilStop => "until-stop",
        }
    }

    pub fn of_label(label: &str) -> Open {
        let all = [Open::Always, Open::UntilStop];
        let found = all.into_iter().find(|o| o.label() == label);
        found.unwrap_or_default()
    }
}

/// What replaces the files of the proxy image
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ProxyFiles {
    /// The allowed hosts; an empty list allows none
    pub hosts: Option<Vec<String>>,
    /// The hosts that need a credential
    pub credential_hosts: Option<Vec<String>>,
    /// The path of the user's own squid.conf, and its text
    pub squid: Option<(String, String)>,
    pub open: Open,
}

impl ProxyFiles {
    /// For a proxy that only loses a login (cred disable). That must not fail, so the
    /// proxy is never more open than `old`, and a new squid_file closes it
    pub fn not_wider(mut self, old: Open) -> ProxyFiles {
        if self.squid.is_some() || old == Open::No {
            self.open = Open::No;
        } else if old == Open::UntilStop && self.open == Open::No {
            self.open = old;
        }
        self
    }

    /// The files that sbxctr makes: their name, the place in the proxy, and their
    /// text
    fn made(&self) -> Vec<(&'static str, &'static str, String)> {
        let hosts = self.hosts.as_deref().map(hosts::file_text);
        let credential_hosts = self.credential_hosts.as_deref().map(hosts::file_text);
        let squid = self.squid.as_ref().map(|(_, text)| text.clone());
        let open = (self.open != Open::No).then(|| OPEN_MODE.to_string());
        let all = [
            hosts.map(|t| (HOSTS_FILE, HOSTS_TARGET, t)),
            credential_hosts.map(|t| (CREDENTIAL_HOSTS_FILE, CREDENTIAL_HOSTS_TARGET, t)),
            squid.map(|t| (SQUID_FILE, "/config/squid.conf", t)),
            open.map(|t| (MODE_FILE, MODE_TARGET, t)),
        ];
        all.into_iter().flatten().collect()
    }

    /// The mounts over the files of the image, from folder `dir`; the name of each
    /// file ends with `suffix`
    pub fn binds(&self, dir: &str, suffix: &str) -> Vec<Bind> {
        let bind = |(file, target, _): (&str, &str, String)| Bind {
            source: format!("{dir}/{file}{suffix}"),
            target: target.into(),
            mode: "ro".into(),
        };
        self.made().into_iter().map(bind).collect()
    }

    /// A hash of what the mounts hold
    pub fn contents(&self) -> String {
        let texts: Vec<String> = self.made().into_iter().map(|(_, _, t)| t).collect();
        sys::sha256_text(&texts.join("\0"))
    }

    /// Whether the files in folder `dir` are those that the proxy should have
    pub fn in_place(&self, dir: &str) -> bool {
        self.made().iter().all(|(file, _, text)| {
            std::fs::read_to_string(format!("{dir}/{file}")).is_ok_and(|t| t == *text)
        })
    }
}

/// The setting that decides about the hosts
enum Hosts {
    /// allowed_hosts, with the config file that holds it
    List(String, String),
    /// allowed_hosts_file, with the config file that sets allowed_hosts too
    File(String, Option<String>),
}

/// Every place that the system passes on the way to `path`: each folder, each
/// symlink, and the file itself. Whoever can write one of them decides what `path` is
fn places(path: &str) -> Vec<String> {
    let mut left: Vec<String> = path.rsplit('/').map(String::from).collect();
    let (mut at, mut out) = (String::new(), Vec::new());
    // as many symlinks as Linux follows
    let mut links = 40;
    while let Some(part) = left.pop() {
        match part.as_str() {
            "" | "." => continue,
            ".." => {
                at.truncate(at.rfind('/').unwrap_or(0));
                continue;
            }
            _ => {}
        }
        let next = format!("{at}/{part}");
        out.push(next.clone());
        match std::fs::read_link(&next) {
            Ok(to) if links > 0 => {
                links -= 1;
                let to = to.to_string_lossy().into_owned();
                if to.starts_with('/') {
                    at.clear();
                }
                left.extend(to.rsplit('/').map(String::from));
            }
            _ => at = next,
        }
    }
    out
}

/// Whether the agent of project `root`, or that of another project, can write the
/// file, or a link or a folder on the way to it
pub fn agent_can_write(root: &str, path: &str) -> bool {
    let own = ["mnt-home", "mnt-workspaces"].map(|m| real(&format!("{root}/{m}")));
    let writable = |p: &String| own.iter().any(|d| within(p, d)) || agent_folder(p).is_some();
    places(path).iter().any(writable)
}

/// The problem of a file that the user named in `key`, if any: it holds the walls
/// of the sandbox, so neither the agent of project `root` nor that of another
/// project may be able to change it
fn file_problem(root: &str, key: &str, path: &str) -> Option<Message> {
    if agent_can_write(root, path) {
        return Some((
            format!("{key} {path} is writable by the agent"),
            "move the file out of mnt-workspaces/ and mnt-home/".into(),
        ));
    }
    (!sys::is_file(path)).then(|| {
        (
            format!("{key} {path} is not a file"),
            format!("create it, or remove {key}"),
        )
    })
}

impl App {
    /// The files of the proxy and its credentials, both checked before any change
    pub fn check_proxy_settings(&mut self) -> Result<(ProxyFiles, Credentials)> {
        let files = self.check_proxy_files()?;
        let credentials = self.check_credentials()?;
        Ok((self.open_hosts(files, &credentials), credentials))
    }

    /// Adds the hosts of the enabled credential files to the files of the proxy
    pub fn open_hosts(&mut self, mut files: ProxyFiles, credentials: &Credentials) -> ProxyFiles {
        files.credential_hosts = credentials.hosts();
        // always a list, also an empty one: the image that runs can have open hosts
        let mut open = files.hosts.take().unwrap_or_default();
        open.extend(credentials.open_hosts());
        if let Some((path, text)) = files.squid.as_ref().filter(|_| !open.is_empty()) {
            let rules = text.lines().filter(|l| !l.trim_start().starts_with('#'));
            if !rules.into_iter().any(|l| l.contains(HOSTS_TARGET)) {
                self.ui.warn(
                    format!("squid_file {path} does not read {HOSTS_TARGET}, so your allowed hosts have no effect"),
                    format!("add a rule with \"{HOSTS_TARGET}\", as in the squid.conf of the proxy image"),
                );
            }
        }
        files.hosts = Some(hosts::reduced(open));
        files
    }

    /// The project file wins over the user file, whichever of the two keys it has
    fn hosts_setting(&self) -> Option<Hosts> {
        if let Some(path) = find_key("proxy", "allowed_hosts_file").env_value() {
            return Some(Hosts::File(path, None));
        }
        let files = [
            (&self.project, self.project_file()),
            (&self.user, user_config_path()),
        ];
        files.into_iter().find_map(|(values, file)| {
            let list = file_value(values, "proxy.allowed_hosts");
            match (file_value(values, "proxy.allowed_hosts_file"), list) {
                (Some(path), list) => Some(Hosts::File(path, list.map(|_| file))),
                (None, Some(list)) => Some(Hosts::List(list, file)),
                (None, None) => None,
            }
        })
    }

    /// Checks allowed_hosts, allowed_hosts_file, squid_file, and allow_all_hosts, and returns what
    /// they say. A value that cannot be used ends the command
    pub fn check_proxy_files(&mut self) -> Result<ProxyFiles> {
        // config validate has a line for each of them already
        if !self.ui.report {
            let broken = self
                .broken
                .iter()
                .find(|(_, id)| id.starts_with("proxy.") && !id.starts_with("proxy.credentials."));
            if let Some((file, id)) = broken {
                let key = id.trim_start_matches("proxy.");
                let msg = format!("{key} for [proxy] in {file} cannot be used");
                self.ui.problem(
                    msg,
                    "correct it as the warning says; without it, the proxy would have other rules than you want",
                )?;
            }
        }
        let mut files = ProxyFiles::default();
        match self.hosts_setting() {
            None => {}
            Some(Hosts::List(list, file)) => match hosts::from_key(&list) {
                Ok(h) => files.hosts = Some(h),
                Err(all) => {
                    let named = |(msg, hint)| (format!("allowed_hosts in {file}: {msg}"), hint);
                    let all: Vec<Message> = all.into_iter().map(named).collect();
                    self.ui.problems(&all)?;
                }
            },
            Some(Hosts::File(path, both)) => {
                if let Some(file) = both {
                    self.ui.warn(
                        format!("allowed_hosts in {file} has no effect, as allowed_hosts_file is set too"),
                        "remove one of them",
                    );
                }
                files.hosts = self.hosts_of_file(&path)?;
            }
        }
        files.squid = self.check_squid_file()?;
        match self.all_hosts().as_str() {
            "false" => {}
            "true" => {
                files.open = Open::Always;
                if self.get("proxy", "squid_file").is_some() {
                    self.ui.problem(
                        "allow_all_hosts and squid_file in [proxy] exclude each other, as sbxctr does not change your rules",
                        "remove one of them; with squid_file, its own rules decide which hosts are open",
                    )?;
                }
            }
            v => self.ui.problem(
                format!("[proxy] allow_all_hosts is '{v}'"),
                "use true or false",
            )?,
        }
        Ok(files)
    }

    /// The value of allow_all_hosts. As for the hosts, the project file wins: its own
    /// list or rules are not opened by the user file. An empty value is a wrong one
    fn all_hosts(&self) -> String {
        let id = "proxy.allow_all_hosts";
        let of = |v: &Option<Values>| v.as_ref().and_then(|v| v.get(id).cloned());
        let own = ["allowed_hosts", "allowed_hosts_file", "squid_file"]
            .iter()
            .any(|k| file_value(&self.project, &format!("proxy.{k}")).is_some());
        of(&self.project)
            .or_else(|| of(&self.user).filter(|_| !own))
            .unwrap_or_else(|| "false".into())
    }

    /// The files for 'proxy-restart --allow-all-hosts'
    pub fn opened(&self, mut files: ProxyFiles) -> Result<ProxyFiles> {
        if let Some((path, _)) = &files.squid {
            return Err(fail_hint(
                format!(
                    "--allow-all-hosts does not work with squid_file {path}, as sbxctr does not change your rules"
                ),
                "remove squid_file from [proxy], or open the hosts in your file",
            ));
        }
        if files.open == Open::No {
            files.open = Open::UntilStop;
        }
        Ok(files)
    }

    /// The files for a proxy that takes the place of the one that `owner` has: while
    /// that runs, it stays open after 'proxy-restart --allow-all-hosts'. A stopped one
    /// does not open the next
    pub fn still_open(&self, files: &ProxyFiles, owner: &Owner) -> Result<ProxyFiles> {
        let mut files = files.clone();
        let old = self.containers(owner)?.remove(PROXY);
        if files.open == Open::No && old.is_some_and(|f| f.running && f.open == Open::UntilStop) {
            if let Some((path, _)) = &files.squid {
                return Err(fail_hint(
                    format!(
                        "the proxy is open until it stops, and squid_file {path} cannot change that"
                    ),
                    format!("run '{} proxy-restart' to use squid_file", prog()),
                ));
            }
            files.open = Open::UntilStop;
        }
        Ok(files)
    }

    /// The warning while a proxy runs that is open
    pub fn warn_open(&mut self, open: Open) {
        if open == Open::No {
            return;
        }
        let text = match self.is_shared() {
            true => "the shared proxy is open: the agents of all projects reach all public hosts",
            false => "the proxy is open: the agent reaches all public hosts",
        };
        let run = format!("run '{} proxy-restart'", prog());
        let hint = match self.all_hosts() == "true" {
            true => format!("to close it, remove allow_all_hosts from [proxy], and {run}"),
            false => format!("to close it, {run}"),
        };
        self.ui.warn(text, hint);
    }

    /// A setting must not name a file that sbxctr overwrites
    fn made_problem(&self, key: &str, path: &str) -> Option<Message> {
        let made = [HOSTS_FILE, CREDENTIAL_HOSTS_FILE, SQUID_FILE, MODE_FILE]
            .map(|f| real(&format!("{}/{f}", self.proxy_owner().files)));
        made.contains(&real(path)).then(|| {
            (
                format!("{key} {path} is a file that sbxctr writes for Squid"),
                "give your file another name".into(),
            )
        })
    }

    fn hosts_of_file(&mut self, path: &str) -> Result<Option<Vec<String>>> {
        let mut problem = file_problem(&self.root, "allowed_hosts_file", path);
        problem = problem.or_else(|| self.made_problem("allowed_hosts_file", path));
        if let Some((msg, hint)) = problem {
            self.ui.problem(msg, hint)?;
            return Ok(None);
        }
        match hosts::from_file(&sys::read(path)?) {
            Ok(h) => Ok(Some(h)),
            Err(all) => {
                let named = |(line, (msg, hint))| (format!("{path}:{line}: {msg}"), hint);
                let all: Vec<Message> = all.into_iter().map(named).collect();
                self.ui.problems(&all)?;
                Ok(None)
            }
        }
    }

    /// Checks squid_file; Squid checks its rules before the proxy starts
    fn check_squid_file(&mut self) -> Result<Option<(String, String)>> {
        let Some(path) = self.get("proxy", "squid_file") else {
            return Ok(None);
        };
        let problem = file_problem(&self.root, "squid_file", &path);
        let problem = problem.or_else(|| self.made_problem("squid_file", &path));
        if let Some((msg, hint)) = problem {
            self.ui.problem(msg, hint)?;
            return Ok(None);
        }
        let text = sys::read(&path)?;
        Ok(Some((path, text)))
    }

    /// Writes the files for the proxy of `spec`. Squid checks them before they take
    /// their place and before a container changes, so that a mistake leaves the
    /// running proxy as it is
    pub fn ready_proxy_files(&mut self, files: &ProxyFiles, spec: &Spec) -> Result<()> {
        let paths: Vec<(String, String)> = files
            .made()
            .into_iter()
            .map(|(file, _, text)| (format!("{}/{file}", spec.owner.files), text))
            .collect();
        for (file, text) in &paths {
            let new = format!("{file}.new");
            sys::mkdir(&sys::parent(file))?;
            sys::write(&new, text)?;
            // Squid does not run as you
            sys::chmod(&new, 0o644).or_fail(format!("cannot set the mode of {new}"))?;
        }
        let (ok, why) = self.squid_check(spec, &files.binds(&spec.owner.files, ".new"))?;
        // Squid names each rule that it reads. Rules of an older image or of
        // squid_file would let requests pass without a credential
        let unused = files.credential_hosts.is_some() && !why.contains(CREDENTIAL_HOSTS_TARGET);
        let no_mode = files.open != Open::No && !why.contains(MODE_TARGET);
        if !ok || unused || no_mode {
            for (file, _) in &paths {
                let _ = std::fs::remove_file(format!("{file}.new"));
            }
        }
        if ok && unused {
            return Err(match &files.squid {
                Some((path, _)) => fail_hint(
                    format!(
                        "squid_file {path} does not read {CREDENTIAL_HOSTS_TARGET}, so the enabled credentials would have no effect"
                    ),
                    "start again from the squid.conf of the proxy image, or disable the credentials",
                ),
                None => fail_hint(
                    "the proxy image has no rules for credentials; the proxy is not changed",
                    format!("run '{} update' to get version 2.3.0 or later", prog()),
                ),
            });
        }
        if ok && no_mode {
            return Err(fail_hint(
                "the proxy image cannot open all hosts; the proxy is not changed",
                format!("run '{} update' to get version 2.5.0 or later", prog()),
            ));
        }
        if !ok {
            let named = |l: &&str| ["ERROR", "FATAL", "Error"].iter().any(|w| l.contains(w));
            let lines: Vec<&str> = why.lines().filter(named).collect();
            errln(&if lines.is_empty() {
                why
            } else {
                lines.join("\n")
            });
            return Err(match &files.squid {
                Some((path, _)) => fail_hint(
                    format!("Squid cannot use squid_file {path}; the proxy is not changed"),
                    "correct what the lines above name",
                ),
                None => fail_hint(
                    "Squid cannot use the files of the proxy image; the proxy is not changed",
                    format!("run '{} update' to get a newer image", prog()),
                ),
            });
        }
        for (file, _) in &paths {
            std::fs::rename(format!("{file}.new"), file).or_fail(format!("cannot write {file}"))?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_file_that_the_agent_can_change_is_refused() {
        let d = tempfile::tempdir().unwrap();
        let root = real(d.path().to_str().unwrap());
        for dir in ["mnt-home", "mnt-workspaces/r", "own"] {
            std::fs::create_dir_all(format!("{root}/{dir}")).unwrap();
        }
        for f in ["mnt-home/f", "mnt-workspaces/r/f", "own/f"] {
            std::fs::write(format!("{root}/{f}"), "").unwrap();
        }
        let link = |to: &str, at: &str| {
            std::os::unix::fs::symlink(format!("{root}/{to}"), format!("{root}/{at}")).unwrap();
        };
        link("mnt-home/f", "own/to-agent");
        link("own/f", "mnt-home/from-agent");
        link("mnt-home", "own/dir");
        // links of the agent in the middle: the ends are outside of its folders
        std::fs::create_dir(format!("{root}/mnt-home/d")).unwrap();
        link("mnt-home/from-agent", "own/chain");
        link("own", "mnt-home/to-own");
        link("mnt-home/to-own", "own/dirchain");
        link("own/loop", "own/loop");
        // another project, whose agent can write below it
        std::fs::create_dir_all(format!("{root}/b/mnt-workspaces/r")).unwrap();
        std::fs::write(format!("{root}/b/sbxctr.toml"), "").unwrap();
        std::fs::write(format!("{root}/b/mnt-workspaces/r/f"), "").unwrap();
        std::fs::write(format!("{root}/b/f"), "").unwrap();
        let why = |p: &str| {
            let p = file_problem(&root, "squid_file", &format!("{root}/{p}"));
            p.map(|m| m.0.rsplit(" is ").next().unwrap().to_string())
        };
        for p in [
            "mnt-home/f",
            "mnt-workspaces/r/f",
            "mnt-home/missing",
            "own/to-agent",
            "mnt-home/from-agent",
            "own/dir/f",
            "own/dir/from-agent",
            "own/../mnt-home/f",
            "own/chain",
            "own/dirchain/f",
            "b/mnt-workspaces/r/f",
        ] {
            assert_eq!(why(p).unwrap(), "writable by the agent", "{p}");
        }
        assert_eq!(why("own/f"), None);
        assert_eq!(why("b/f"), None);
        assert_eq!(why("own/loop").unwrap(), "not a file");
        assert_eq!(why("own").unwrap(), "not a file");
        assert_eq!(why("missing").unwrap(), "not a file");
    }
}
