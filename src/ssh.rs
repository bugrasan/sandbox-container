//! SSH into an agent in a microVM, which has no exec (AD-110): the login key of the
//! project, the host key of the container, and the command line of ssh. It needs an
//! agent image with sshd, which says so with a label

use std::ffi::OsString;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::app::{App, prog};
use crate::container::{AGENT, Bind, networks_of, podman, podman_out};
use crate::credentials::text_in;
use crate::error::{Error, IoContext, Result, fail, fail_hint};
use crate::sys::{self, re};

/// The label of an agent image that has sshd and fits
const LABEL: &str = "sbxctr.sshd";
/// The user of the agent, as sshd without rights lets in nobody else
const USER: &str = "vscode";
const PORT: &str = "2222";
/// The files in sbx-local/.ssh/
const LOGIN_KEY: &str = "id_ed25519";
const KNOWN_HOSTS: &str = "known_hosts";
/// Linux takes no longer argument, and ssh gets the whole command as one
const MAX_LINE: usize = 128 * 1024;
/// Where the agent finds the public login key
const LOGIN_TARGET: &str = "/etc/sbxctr/authorized_keys";
/// How long up waits for sshd, and how long one answer may take. The agent decides what
/// answers, so each step has a limit
const READY: Duration = Duration::from_secs(20);
const ANSWER: Duration = Duration::from_secs(10);
const ANSWER_SIZE: u64 = 64 * 1024;

/// Runs in the VM, next to the login shell. The host key is made at the first start, in a
/// folder that no mount can cover, so each container has its own, and none is in an
/// image or on the host; the public half comes last, so without it all is made again.
/// sshd gives a session no variable of the container, so it gets them with SetEnv; only
/// the first SetEnv counts. With SHLVL, bash does not take the session for a login over
/// the network, for which it would read ~/.bashrc also without a terminal. MaxStartups:
/// each exec is a connection, and by default sshd refuses some when 10 come at once
pub const SSHD: &str = r#"d=/var/tmp/sbxctr-ssh; mkdir -p -m 700 "$d"; [ -s "$d/key.pub" ] || { rm -f "$d"/*; ssh-keygen -q -t ed25519 -N '' -C '' -f "$d/new" && mv "$d/new" "$d/key" && mv "$d/new.pub" "$d/key.pub"; }
e=' "SHLVL=1"'; while IFS= read -r -d '' v; do case $v in *$'\n'*|TERM=*|HOSTNAME=*|PWD=*|OLDPWD=*|SHLVL=*|_=*) continue ;; esac; v=${v//\\/\\\\}; e+=" \"${v//\"/\\\"}\""; done < <(env -0)
while :; do /usr/sbin/sshd -D -e -f /dev/null -p 2222 -h "$d/key" -o AuthorizedKeysFile=/etc/sbxctr/authorized_keys -o AuthenticationMethods=publickey -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o UsePAM=no -o DisableForwarding=yes -o MaxStartups=1000 -o PermitUserRC=no -o PidFile=none -o LogLevel=ERROR -o "SetEnv=${e# }" 2>"$d/log"; sleep 1; done"#;
const HOST_KEY: &str = "/var/tmp/sbxctr-ssh/key.pub";

/// The programs of this host that exec needs then
pub const TOOLS: [&str; 3] = ["ssh", "ssh-keygen", "nsenter"];

/// The public half of a login key, or none when the file holds no key. The mode comes
/// first: ssh refuses a key that others can read
fn public_half(key: &str) -> Result<Option<String>> {
    if !sys::is_file(key) {
        return Ok(None);
    }
    sys::chmod(key, 0o600).or_fail(format!("cannot set the mode of {key}"))?;
    let mut c = Command::new("ssh-keygen");
    c.args(["-y", "-P", "", "-f", key]).stdin(Stdio::null());
    let o = sys::capture(c)?;
    Ok((o.code == 0 && !o.out.trim().is_empty()).then_some(o.out))
}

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
/// the folder `dir` of the container, and each word as it is. Every shell reads single
/// quotes in the same way. The shell stays, as ssh has only 255 for a command that a
/// signal ended
fn remote(dir: &str, words: &[OsString]) -> OsString {
    let quoted = |w: &[u8]| {
        let mut out = b"'".to_vec();
        for b in w {
            match b {
                b'\'' => out.extend(br"'\''"),
                b => out.push(*b),
            }
        }
        out.push(b'\'');
        out
    };
    let dir = if dir.is_empty() { "/" } else { dir };
    let mut line = b"cd ".to_vec();
    line.extend(quoted(dir.as_bytes()));
    line.extend(b" && {");
    for w in words {
        line.push(b' ');
        line.extend(quoted(w.as_bytes()));
    }
    line.extend(b"; exit $?; }");
    OsString::from_vec(line)
}

impl App {
    fn ssh_dir(&self) -> String {
        format!("{}/.ssh", self.local_dir())
    }

    /// The mount of the public login key
    pub fn login_bind(&self) -> Bind {
        Bind {
            source: format!("{}/{LOGIN_KEY}.pub", self.ssh_dir()),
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
        let dir = self.ssh_dir();
        sys::mkdir(&dir)?;
        sys::chmod(&dir, 0o700).or_fail(format!("cannot set the mode of {dir}"))?;
        let key = format!("{dir}/{LOGIN_KEY}");
        let public = match public_half(&key)? {
            Some(p) => p,
            None => {
                // it gets its name when it is whole
                let new = format!("{dir}/.{LOGIN_KEY}.new");
                for f in [&new, &format!("{new}.pub")] {
                    let _ = std::fs::remove_file(f);
                }
                let mut c = Command::new("ssh-keygen");
                c.args(["-q", "-t", "ed25519", "-N", "", "-C"])
                    .arg(format!("sbxctr {}", self.name))
                    .args(["-f", &new])
                    .stdin(Stdio::null());
                let o = sys::capture(c)?;
                if o.code != 0 {
                    let last = o.err.trim_end().lines().last().unwrap_or("no message");
                    return Err(fail(format!("cannot make the key {key}: {last}")));
                }
                std::fs::rename(&new, &key).or_fail(format!("cannot write {key}"))?;
                let _ = std::fs::remove_file(format!("{new}.pub"));
                self.ui.ok(&key, "Created", "");
                public_half(&key)?.ok_or_else(|| fail(format!("cannot read the key {key}")))?
            }
        };
        // in place, and not by a rename: an agent that runs has this very file mounted
        let file = format!("{key}.pub");
        if sys::read(&file).ok().as_ref() != Some(&public) {
            sys::write(&file, &public)?;
        }
        sys::chmod(&file, 0o644).or_fail(format!("cannot set the mode of {file}"))
    }

    /// Writes the host key of the running agent to known_hosts. Podman reads it from the
    /// container, so nobody in between can offer another one
    fn write_known_hosts(&self, agent: &str) -> Result<()> {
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
        let file = format!("{dir}/{KNOWN_HOSTS}");
        let what = || format!("cannot write {file}");
        // two commands at the same time each see a whole file
        let tmp = tempfile::Builder::new()
            .prefix(".known_hosts.")
            .tempfile_in(&dir)
            .or_fail(what())?;
        std::fs::write(tmp.path(), line).or_fail(what())?;
        tmp.persist(&file).map_err(|e| e.error).or_fail(what())?;
        Ok(())
    }

    /// ssh with a command for the agent, in the network namespace of its container: no
    /// port is open on the host. The agent decides what answers, so ssh reads no config of
    /// yours, offers no other key, and passes nothing on
    pub fn ssh_command(&self, agent: &str, words: &[OsString], tty: bool) -> Result<Command> {
        self.write_known_hosts(agent)?;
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
        // in the folder of the keys, as ssh gives a meaning to some characters of a path
        c.current_dir(self.ssh_dir());
        c.args(["-F", "none", "-p", PORT, "-i", LOGIN_KEY]);
        for (key, value) in [
            ("IdentitiesOnly", "yes"),
            ("IdentityAgent", "none"),
            ("PreferredAuthentications", "publickey"),
            ("BatchMode", "yes"),
            ("HostKeyAlias", agent),
            ("UserKnownHostsFile", KNOWN_HOSTS),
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
            c.arg("-o").arg(format!("{key}={value}"));
        }
        c.arg(if tty { "-tt" } else { "-T" });
        let line = remote(dir, words);
        if line.len() >= MAX_LINE {
            return Err(fail_hint(
                "the command is too long for an agent in a microVM: at most 128 KiB with its quotes",
                "put it into a script in mnt-workspaces/, or pass the data through a pipe",
            ));
        }
        c.args([&format!("{USER}@{address}"), "--"]).arg(line);
        Ok(c)
    }

    /// The command of exec for an agent with sshd
    pub fn exec_over_ssh(&self, agent: &str, words: &[OsString], tty: bool) -> Result<Command> {
        let shell = ["bash".into()];
        let words = if words.is_empty() { &shell } else { words };
        let mut c = self.ssh_command(agent, words, tty)?;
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
                        "run '{0} stop' and '{0} start'; if that does not help, see /var/tmp/sbxctr-ssh/log in the agent with '{0} attach'",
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
        let mut words: Vec<OsString> = ["printf", "%s|", "a'b", "", "$X;`x`", "of=~/x:~"]
            .map(OsString::from)
            .to_vec();
        words.extend(["~", "a\tb\nc", "\u{85}", "\\"].map(OsString::from));
        words.push(OsString::from_vec(vec![b'x', 0xff]));
        let mut want = Vec::new();
        for w in &words[2..] {
            want.extend(w.as_bytes());
            want.push(b'|');
        }
        for shell in ["bash", "sh"] {
            let o = Command::new(shell)
                .arg("-c")
                .arg(remote("/", &words))
                .output()
                .unwrap();
            assert_eq!(o.stdout, want, "{shell}");
        }
        let line = remote("/work's place", &["x".into()]);
        assert_eq!(line, r"cd '/work'\''s place' && { 'x'; exit $?; }");
        assert_eq!(remote("", &["x".into()]), "cd '/' && { 'x'; exit $?; }");
    }

    #[test]
    fn the_script_uses_the_paths_of_this_file() {
        for part in [LOGIN_TARGET, PORT, HOST_KEY.trim_end_matches("/key.pub")] {
            assert!(SSHD.contains(part), "{part}");
        }
    }
}
