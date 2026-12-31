//! The files of the proxy that the user can set (AD-99): the allowed hosts, and a
//! Squid file of their own. Without them, those of the proxy image apply

use std::os::unix::fs::PermissionsExt;

use crate::app::{App, file_value};
use crate::config::{find_key, user_config_path};
use crate::error::Result;
use crate::hosts;
use crate::sys::{self, real, within};
use crate::ui::Message;

/// Where the file of the image reads the allowed hosts
const HOSTS_TARGET: &str = "/config/allowed-hosts";
/// The file that sbxctr makes for Squid, below the project folder
const HOSTS_FILE: &str = "sbx-local/allowed-hosts";

/// What replaces the files of the proxy image
#[derive(Debug, Default, PartialEq, Eq)]
pub struct ProxyFiles {
    /// The allowed hosts; an empty list allows none
    pub hosts: Option<Vec<String>>,
    /// The path of the user's own squid.conf
    pub squid: Option<String>,
}

/// The setting that decides about the hosts
enum Hosts {
    /// allowed_hosts, with the config file that holds it
    List(String, String),
    /// allowed_hosts_file, with the config file that sets allowed_hosts too
    File(String, Option<String>),
}

/// The problem of a file that the user named in `key`, if any: it holds the walls
/// of the sandbox, so the agent of project `root` must not be able to change it
fn file_problem(root: &str, key: &str, path: &str) -> Option<Message> {
    let name = sys::basename(path);
    // the path itself, a link in its last part, and the file that it leads to
    let places = [
        path.to_string(),
        format!("{}/{name}", real(&sys::parent(path))),
        real(path),
    ];
    for m in ["mnt-home", "mnt-workspaces"] {
        let dir = format!("{root}/{m}");
        if places
            .iter()
            .any(|p| within(p, &dir) || within(p, &real(&dir)))
        {
            return Some((
                format!("{key} {path} is writable by the agent"),
                "move the file out of mnt-workspaces/ and mnt-home/".into(),
            ));
        }
    }
    (!sys::is_file(path)).then(|| {
        (
            format!("{key} {path} is not a file"),
            format!("create it, or remove {key}"),
        )
    })
}

impl App {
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

    /// Checks allowed_hosts, allowed_hosts_file, and squid_file, and returns what
    /// they say. A value that cannot be used ends the command: the hosts of the
    /// image can be more than the user wants
    pub fn check_proxy_files(&mut self) -> Result<ProxyFiles> {
        // config validate has a line for each of them already
        if !self.ui.report {
            let broken = self.broken.iter().find(|(_, id)| id.starts_with("proxy."));
            if let Some((file, id)) = broken {
                let key = id.trim_start_matches("proxy.");
                let msg = format!("{key} in [proxy] of {file} has a wrong value");
                self.ui.problem(
                    msg,
                    "correct it as the warning says; without it, the setting of the proxy image would apply",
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
        files.squid = self.check_squid_file(files.hosts.is_some())?;
        Ok(files)
    }

    fn hosts_of_file(&mut self, path: &str) -> Result<Option<Vec<String>>> {
        let mut problem = file_problem(&self.root, "allowed_hosts_file", path);
        let own = format!("{}/{HOSTS_FILE}", self.root);
        if problem.is_none() && real(path) == real(&own) {
            problem = Some((
                format!("allowed_hosts_file {path} is the file that sbxctr writes for Squid"),
                "give your file another name".into(),
            ));
        }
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

    /// Checks squid_file; Squid checks its rules before the proxy starts. `hosts`:
    /// the user set the allowed hosts
    fn check_squid_file(&mut self, hosts: bool) -> Result<Option<String>> {
        let Some(path) = self.get("proxy", "squid_file") else {
            return Ok(None);
        };
        if let Some((msg, hint)) = file_problem(&self.root, "squid_file", &path) {
            self.ui.problem(msg, hint)?;
            return Ok(None);
        }
        // Squid runs as a user that is not you on the host
        let mode = std::fs::metadata(&path).map_or(0, |m| m.permissions().mode());
        if mode & 0o004 == 0 {
            self.ui.problem(
                format!("squid_file {path} is not readable for the proxy"),
                format!("run 'chmod o+r {}'", sys::sh_word(&path)),
            )?;
            return Ok(None);
        }
        let text = sys::read(&path)?;
        let rules = text.lines().filter(|l| !l.trim_start().starts_with('#'));
        if hosts && !rules.into_iter().any(|l| l.contains(HOSTS_TARGET)) {
            self.ui.warn(
                format!("squid_file {path} does not read {HOSTS_TARGET}, so your allowed hosts have no effect"),
                format!("add a rule with \"{HOSTS_TARGET}\", as in the squid.conf of the proxy image"),
            );
        }
        Ok(Some(real(&path)))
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
        ] {
            assert_eq!(why(p).unwrap(), "writable by the agent", "{p}");
        }
        assert_eq!(why("own/f"), None);
        assert_eq!(why("own").unwrap(), "not a file");
        assert_eq!(why("missing").unwrap(), "not a file");
    }
}
