//! SSH into an agent in a microVM, which has no exec (AD-110): the login key of the
//! project, the host key of the container, and the command line of ssh. It needs an
//! agent image with sshd, which says so with a label

use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::app::{App, prog};
use crate::container::{AGENT, Bind, networks_of, podman, podman_out};
use crate::credentials::text_in;
use crate::error::{Error, IoContext, Result, fail, fail_hint, usage};
use crate::sys::{self, re, sh_word};

/// The label of an agent image that has sshd and fits
const LABEL: &str = "sbxctr.sshd";
/// The user of the agent, as sshd without rights lets in nobody else
const USER: &str = "vscode";
const PORT: &str = "2222";
/// Where the agent finds the public login key
const LOGIN_TARGET: &str = "/etc/sbxctr/authorized_keys";
/// How long up waits for sshd, and how long one answer may take. The agent decides what
/// answers, so each step has a limit
const READY: Duration = Duration::from_secs(20);
const ANSWER: Duration = Duration::from_secs(10);
const ANSWER_SIZE: u64 = 64 * 1024;

/// Runs in the VM, next to the login shell. The host key is made at the first start, in a
/// folder that no mount can cover, so each container has its own, and none is in an
/// image or on the host. sshd gives a session no variable of the container, so it gets
/// them with SetEnv; only the first SetEnv counts
pub const SSHD: &str = r#"d=/var/tmp/sbxctr-ssh; mkdir -p -m 700 "$d"; [ -s "$d/key" ] || ssh-keygen -q -t ed25519 -N '' -C '' -f "$d/key"
e=; while IFS= read -r -d '' v; do case $v in *$'\n'*|TERM=*|HOSTNAME=*|PWD=*|OLDPWD=*|SHLVL=*|_=*) continue ;; esac; v=${v//\\/\\\\}; e+=" \"${v//\"/\\\"}\""; done < <(env -0)
while :; do /usr/sbin/sshd -D -e -f /dev/null -p 2222 -h "$d/key" -o AuthorizedKeysFile=/etc/sbxctr/authorized_keys -o AuthenticationMethods=publickey -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o UsePAM=no -o DisableForwarding=yes -o PermitUserRC=no -o PidFile=none -o LogLevel=ERROR -o "SetEnv=${e# }" 2>"$d/log"; sleep 1; done"#;
const HOST_KEY: &str = "/var/tmp/sbxctr-ssh/key.pub";

/// The programs of this host that exec needs then
pub const TOOLS: [&str; 3] = ["ssh", "ssh-keygen", "nsenter"];

/// Whether an image, or a container that was made from it, has sshd
fn has_label(kind: &str, name: &str) -> Result<bool> {
    let labels = match kind {
        "image" => ".Labels",
        _ => ".Config.Labels",
    };
    let form = format!("--format={{{{index {labels} \"{LABEL}\"}}}}");
    let kind = format!("--type={kind}");
    let what = format!("cannot read the labels of {name}");
    Ok(podman_out(["inspect", &kind, &form, name], &what)?.trim() == "1")
}

pub fn image_has_sshd(image: &str) -> Result<bool> {
    has_label("image", image)
}

pub fn container_has_sshd(container: &str) -> Result<bool> {
    has_label("container", container)
}

/// The line of known_hosts for a host key. The agent can write the file that it comes
/// from, so nothing but a key gets through
fn known_host(name: &str, key: &str) -> Option<String> {
    let found = re!(r"^(ssh-ed25519 [A-Za-z0-9+/]{43,100}={0,2})\s*$").captures(key)?;
    Some(format!("{name} {}\n", &found[1]))
}

/// The command for the shell at the other side, as podman exec would run the words: in
/// the folder `dir` of the container, and each word as it is
fn remote(dir: &str, words: &[String]) -> String {
    let words: Vec<String> = words.iter().map(|w| sh_word(w)).collect();
    let dir = if dir.is_empty() { "/" } else { dir };
    format!("cd {} && exec {}", sh_word(dir), words.join(" "))
}

impl App {
    fn ssh_dir(&self) -> String {
        format!("{}/.ssh", self.local_dir())
    }

    fn login_key(&self) -> String {
        format!("{}/id_ed25519", self.ssh_dir())
    }

    /// The mount of the public login key
    pub fn login_bind(&self) -> Bind {
        Bind {
            source: format!("{}.pub", self.login_key()),
            target: LOGIN_TARGET.into(),
            mode: "ro".into(),
        }
    }

    /// Checks the programs before any change, and makes the login key of the project when
    /// it is missing. The agent never sees sbx-local/, only the public key
    pub fn ready_login_key(&mut self) -> Result<()> {
        if let Some(tool) = TOOLS.iter().find(|t| !sys::has(t)) {
            return Err(fail_hint(
                format!("{tool} not found, which 'exec' needs for an agent in a microVM"),
                self.tool_fix(),
            ));
        }
        let (dir, key) = (self.ssh_dir(), self.login_key());
        sys::mkdir(&dir)?;
        sys::chmod(&dir, 0o700).or_fail(format!("cannot set the mode of {dir}"))?;
        let public = format!("{key}.pub");
        if sys::is_file(&key) && sys::is_file(&public) {
            return Ok(());
        }
        for f in [&key, &public] {
            if sys::exists(f) {
                std::fs::remove_file(f).or_fail(format!("cannot remove {f}"))?;
            }
        }
        let mut c = Command::new("ssh-keygen");
        c.args(["-q", "-t", "ed25519", "-N", "", "-C"])
            .arg(format!("sbxctr {}", self.name))
            .args(["-f", &key])
            .stdin(Stdio::null());
        let o = sys::capture(c)?;
        if o.code != 0 {
            let last = o.err.trim_end().lines().last().unwrap_or("no message");
            return Err(fail(format!("cannot make the key {key}: {last}")));
        }
        self.ui.ok(&key, "Created", "");
        Ok(())
    }

    /// Writes the host key of the running agent to known_hosts. Podman reads it from the
    /// container, so nobody in between can offer another one
    fn write_known_hosts(&self, agent: &str) -> Result<String> {
        let copy = podman(["cp", &format!("{agent}:{HOST_KEY}"), "-"]);
        let archive = sys::feed_limited(copy, Vec::new(), ANSWER, ANSWER_SIZE)?;
        let Some(archive) = archive.filter(|o| o.code == 0) else {
            return Err(fail_hint(
                format!("{agent} has no host key for SSH"),
                format!("run '{} up' again, or 'attach' for its terminal", prog()),
            ));
        };
        let name = Path::new(HOST_KEY).file_name().unwrap_or_default();
        let key = text_in(archive.out.as_bytes(), &name.to_string_lossy()).unwrap_or_default();
        let line = known_host(agent, &key)
            .ok_or_else(|| fail(format!("the host key of {agent} is not valid")))?;
        let dir = self.ssh_dir();
        let file = format!("{dir}/known_hosts");
        let what = || format!("cannot write {file}");
        // two commands at the same time each see a whole file
        let tmp = tempfile::Builder::new()
            .prefix(".known_hosts.")
            .tempfile_in(&dir)
            .or_fail(what())?;
        std::fs::write(tmp.path(), line).or_fail(what())?;
        tmp.persist(&file).map_err(|e| e.error).or_fail(what())?;
        Ok(file)
    }

    /// ssh with a command for the agent, in the network namespace of its container: no
    /// port is open on the host. The agent decides what answers, so ssh reads no config of
    /// yours, offers no other key, and passes nothing on
    pub fn ssh_command(&self, agent: &str, words: &[String], tty: bool) -> Result<Command> {
        let known = self.write_known_hosts(agent)?;
        let form = "--format={{.State.Pid}}|{{.Config.WorkingDir}}";
        let what = format!("cannot read the state of {agent}");
        let state = podman_out(["inspect", "--type=container", form, agent], &what)?;
        let (pid, dir) = state.trim_end().split_once('|').unwrap_or_default();
        let address = networks_of(agent)?.remove(agent).unwrap_or_default();
        if pid.parse::<u32>().is_ok_and(|p| p == 0) || address.is_empty() {
            return Err(fail_hint(
                format!("container {agent} does not run"),
                format!("run '{} up'", prog()),
            ));
        }
        let mut c = podman(["unshare", "nsenter", "--net", "--target", pid, "--", "ssh"]);
        c.args(["-F", "none", "-p", PORT, "-i", &self.login_key()]);
        for (key, value) in [
            ("IdentitiesOnly", "yes"),
            ("IdentityAgent", "none"),
            ("PreferredAuthentications", "publickey"),
            ("BatchMode", "yes"),
            ("HostKeyAlias", agent),
            ("UserKnownHostsFile", &known),
            ("GlobalKnownHostsFile", "/dev/null"),
            ("StrictHostKeyChecking", "yes"),
            ("UpdateHostKeys", "no"),
            ("ClearAllForwardings", "yes"),
            ("ForwardAgent", "no"),
            ("ForwardX11", "no"),
            ("ControlPath", "none"),
            ("EscapeChar", "none"),
            ("ConnectTimeout", "5"),
            ("LogLevel", "ERROR"),
        ] {
            // a path can hold a blank, and ssh splits some values
            c.arg("-o").arg(match value.contains(' ') {
                true => format!("{key}=\"{value}\""),
                false => format!("{key}={value}"),
            });
        }
        c.arg(if tty { "-tt" } else { "-T" });
        c.args([&format!("{USER}@{address}"), "--", &remote(dir, words)]);
        Ok(c)
    }

    /// The command of exec for an agent with sshd
    pub fn exec_over_ssh(
        &self,
        agent: &str,
        words: &[std::ffi::OsString],
        tty: bool,
    ) -> Result<Command> {
        let mut text = Vec::new();
        for w in words {
            let w = w.to_str().ok_or_else(|| {
                usage("a word that is not valid UTF-8 cannot be passed to an agent in a microVM")
            })?;
            text.push(w.to_string());
        }
        if text.is_empty() {
            text.push("bash".into());
        }
        let mut c = self.ssh_command(agent, &text, tty)?;
        c.stdin(Stdio::inherit());
        Ok(c)
    }

    /// Waits until sshd answers in an agent that has it. Only warns: the terminal works
    /// without it
    pub fn wait_ssh(&mut self) -> Result<()> {
        let agent = self.container(AGENT);
        if self.isolation(AGENT)?.has_exec() || !container_has_sshd(&agent)? {
            return Ok(());
        }
        self.ui.working(&agent, "Waiting", "until SSH answers");
        let start = Instant::now();
        loop {
            let answer = match self.ssh_command(&agent, &["true".into()], false) {
                Ok(c) => sys::feed_limited(c, Vec::new(), ANSWER, ANSWER_SIZE)?
                    .is_some_and(|o| o.code == 0),
                // the key comes a moment after the start
                Err(Error::Fail { .. }) => false,
                Err(e) => return Err(e),
            };
            if answer {
                self.ui.ok(&agent, "Ready", "for exec, over SSH");
                return Ok(());
            }
            if start.elapsed() > READY {
                self.ui.warn(
                    format!(
                        "{agent} does not answer over SSH within {}s, so 'exec' fails",
                        READY.as_secs()
                    ),
                    format!(
                        "see /var/tmp/sbxctr-ssh/log in the agent; '{} attach' works without it",
                        prog()
                    ),
                );
                return Ok(());
            }
            sys::sleep(1)?;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_key_gets_into_known_hosts() {
        let key = format!("ssh-ed25519 {}", "A".repeat(68));
        assert_eq!(
            known_host("d.agent", &format!("{key}\n")),
            Some(format!("d.agent {key}\n"))
        );
        for bad in [
            "".to_string(),
            "ssh-ed25519 short".into(),
            format!("{key} comment"),
            format!("{key}\n* {key}"),
            format!("@cert-authority * {key}"),
            key.replace("ed25519", "rsa"),
        ] {
            assert_eq!(known_host("d.agent", &bad), None, "{bad}");
        }
    }

    #[test]
    fn words_reach_the_other_side_as_they_are() {
        let words = ["sh", "-c", "echo $X; exit 3", "", "a'b"].map(String::from);
        let line = remote("/workspaces/my repo", &words);
        let out = Command::new("bash")
            .args([
                "-c",
                &line.replacen("cd /workspaces/my\\ repo && exec sh", "printf '%s|'", 1),
            ])
            .output()
            .unwrap();
        assert_eq!(
            String::from_utf8_lossy(&out.stdout),
            "-c|echo $X; exit 3||a'b|"
        );
        assert!(remote("", &words).starts_with("cd / && exec sh -c "));
    }

    #[test]
    fn the_script_uses_the_paths_of_this_file() {
        for part in [LOGIN_TARGET, PORT, HOST_KEY.trim_end_matches("/key.pub")] {
            assert!(SSHD.contains(part), "{part}");
        }
    }
}
