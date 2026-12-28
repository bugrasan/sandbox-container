//! keep: copies files of a container to a new folder in sbx-keep/ (KP, AD-87),
//! and exec

use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::DirBuilderExt;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, Stdio};

use crate::app::{App, prog};
use crate::cli::{ExecArgs, KeepArgs, print_command_help};
use crate::error::{Result, fail, fail_hint, usage_hint};
use crate::mounts::{MOUNTS_YAML, mount_line};
use crate::pm::broker_off;
use crate::sys::{self, re, sh_word, within};
use crate::ui::out;

const AGENT_HOME: &str = "/home/vscode";
const STAGE: &str = ".partial.";

/// The service of --service
fn service(given: &Option<String>) -> Result<&str> {
    let s = given.as_deref().unwrap_or("agent");
    if !["agent", "proxy", "broker"].contains(&s) {
        return Err(usage_hint(
            format!("unknown service '{s}'"),
            "use agent, proxy, or broker",
        ));
    }
    Ok(s)
}

/// Drops double slashes, '.' components, and slashes at the end
fn clean(p: &str) -> String {
    let parts: Vec<&str> = p.split('/').filter(|c| !["", "."].contains(c)).collect();
    format!("/{}", parts.join("/"))
}

/// KP-05: true if a path of the agent also holds files of the image
fn is_image_path(p: &str) -> bool {
    p == "/home"
        || p.strip_prefix(AGENT_HOME)
            .is_some_and(|r| ["", "/.config", "/.local", "/.local/bin", "/.cache"].contains(&r))
}

/// KP-04, KP-05: the container path that argument `arg` stands for in a service
fn container_path(service: &str, arg: &str, force: bool) -> Result<String> {
    if arg.chars().any(char::is_control) {
        let msg = format!("path {} contains a control character", sh_word(arg));
        return Err(fail_hint(msg, "rename it in the container"));
    }
    if arg.split('/').any(|c| c == "..") {
        let msg = format!("path '{arg}' contains '..'");
        return Err(usage_hint(msg, "name an absolute path in the container"));
    }
    let mut p;
    if service != "agent" {
        if !arg.starts_with('/') {
            return Err(usage_hint(
                format!("path '{arg}' is not absolute"),
                "name the full path in the container, for example /tmp/<file>",
            ));
        }
        p = clean(arg);
    } else {
        p = clean(&match arg.strip_prefix('~') {
            Some(r) if r.is_empty() || r.starts_with('/') => format!("{AGENT_HOME}{r}"),
            _ if arg.starts_with('/') => arg.to_string(),
            _ => format!("{AGENT_HOME}/{arg}"),
        });
        // the shell expands ~ on the host, so $HOME stands for the agent's home
        let home = sys::home();
        let home = if home.starts_with('/') {
            clean(&home)
        } else {
            "/".into()
        };
        if home != "/" && !within(&p, AGENT_HOME) && within(&p, &home) {
            p = format!("{AGENT_HOME}{}", &p[home.len()..]);
        }
    }
    if p == "/" || ["/proc", "/sys", "/dev"].iter().any(|d| within(&p, d)) {
        let hint = "name a deeper path, outside /proc, /sys, and /dev";
        return Err(fail_hint(format!("cannot copy {p}"), hint));
    }
    if p.contains('*') {
        let msg = format!("podman cannot copy a path with '*': {p}");
        return Err(fail_hint(msg, "name the folder above it"));
    }
    if service == "agent" && !force && is_image_path(&p) {
        let msg = format!("{p} also holds files of the image");
        return Err(fail_hint(msg, "name a deeper path, or use --force"));
    }
    Ok(p)
}

/// KP-05: no two paths are equal or nested
fn check_unique(paths: &[String]) -> Result<()> {
    for (i, a) in paths.iter().enumerate() {
        if let Some(b) = paths[i + 1..].iter().find(|b| within(a, b) || within(b, a)) {
            return Err(fail_hint(
                format!("paths '{a}' and '{b}' overlap"),
                "name only the outer one",
            ));
        }
    }
    Ok(())
}

/// KP-10: podman cp reads the container path as a glob pattern
fn escape(p: &str) -> String {
    re!(r"[\\\[\]?]").replace_all(p, r"\$0").into_owned()
}

/// KP-13: what keeps cp from writing mnt-home/<rel>, if anything: the target
/// exists, or a folder above it is a symlink or no folder. The agent can plant a
/// symlink there, and cp would write through it
fn blocker(rel: &str) -> Option<String> {
    let mut path = "mnt-home".to_string();
    for part in rel.split('/') {
        if sys::is_link(&path) {
            return Some(format!("{path} is a symlink"));
        }
        if sys::exists(&path) && !sys::is_dir(&path) {
            return Some(format!("{path} is not a folder"));
        }
        path += &format!("/{part}");
    }
    sys::exists(&path).then(|| format!("{path} exists"))
}

/// KP-11: removes every staging folder; the lock makes them ours or leftovers. A
/// copied folder can lack the permissions that a removal needs. Returns those
/// that are still there
fn remove_stages(dir: &str) -> Vec<String> {
    let mut left = Vec::new();
    for n in sys::names(dir).into_iter().filter(|n| n.starts_with(STAGE)) {
        let p = format!("{dir}/{n}");
        if sys::is_link(&p) || sys::is_file(&p) {
            let _ = fs::remove_file(&p);
        } else {
            sys::add_mode(Path::new(&p), 0o700);
            let _ = fs::remove_dir_all(&p);
        }
        if sys::exists(&p) {
            left.push(p);
        }
    }
    left
}

/// KP-10: copies the paths of container `ctr` to a staging folder in `dir`, then
/// renames it to <service>.<time> and returns that name. podman cp can exit 0
/// without a copy, so each copy is checked
fn copy(dir: &str, ctr: &str, service: &str, paths: &[String]) -> Result<String> {
    let stage = tempfile::Builder::new()
        .prefix(STAGE)
        .tempdir_in(dir)
        .map_err(|_| {
            let hint = "check the free space and that you can write there";
            fail_hint(format!("cannot create a folder in {dir}"), hint)
        })?;
    let stage = stage.keep().to_string_lossy().into_owned();
    for p in paths {
        let target = format!("{stage}{p}");
        let made = fs::create_dir_all(sys::parent(&target)).is_ok();
        let mut c = Command::new("podman");
        c.args(["cp", &format!("{ctr}:{}", escape(p)), &target])
            .stdin(Stdio::null());
        if !made
            || sys::run(c)? != 0
            || sys::is_link(&target)
            || !(sys::is_file(&target) || sys::is_dir(&target))
        {
            return Err(fail_hint(
                format!("cannot copy {p} from {ctr}"),
                "check the path, also the target of a symlink; files in /tmp of a stopped container are gone",
            ));
        }
    }
    let base = format!("{service}.{}", sys::local_stamp());
    let mut name = base.clone();
    let mut n = 1;
    while sys::exists(format!("{dir}/{name}")) {
        name = format!("{base}-{n}");
        n += 1;
    }
    fs::rename(&stage, format!("{dir}/{name}")).map_err(|_| {
        fail_hint(
            format!("cannot rename {stage}"),
            format!("check that you can write to {dir}"),
        )
    })?;
    Ok(name)
}

impl App {
    pub fn exec(&mut self, a: &ExecArgs, words: &[OsString]) -> Result<()> {
        let service = service(&a.service)?;
        self.load_project_config()?;
        if service == "broker" {
            self.load_config()?;
            if !self.broker_is_on()? {
                return Err(broker_off());
            }
        }
        self.project_name()?;
        self.check_container_folder()?;
        let mut c = Command::new("podman");
        c.args(["exec", "-i"]);
        if sys::stdin_is_tty() && std::io::IsTerminal::is_terminal(&std::io::stdout()) {
            c.arg("-t");
        }
        c.arg(format!("{}.{service}", self.name));
        if words.is_empty() {
            c.arg("bash");
        }
        let e = c.args(words).exec();
        Err(fail(format!(
            "cannot run podman: {}",
            crate::error::reason(&e)
        )))
    }

    /// KP-07, KP-08: whether container `ctr` runs; fails if it is missing or a
    /// mount overlaps one of the paths
    fn keep_running(&self, ctr: &str, paths: &[String]) -> Result<bool> {
        let podman = |args: &[&str]| {
            let mut c = Command::new("podman");
            c.args(args).arg(ctr).stdin(Stdio::null());
            sys::capture(c)
        };
        let form = r#"{{.State.Running}}{{range .Mounts}}{{"\n"}}{{.Destination}}{{end}}"#;
        let o = podman(&["inspect", "--type", "container", "--format", form])?;
        if o.code != 0 {
            if podman(&["container", "exists"])?.code == 1 {
                return Err(fail_hint(
                    format!("container {ctr} does not exist"),
                    format!("run '{} up'; files of a removed container are gone", prog()),
                ));
            }
            return Err(fail_hint(
                format!("cannot read the state of container {ctr}"),
                format!("check it with 'podman inspect {ctr}'"),
            ));
        }
        let mut lines = o.out.lines();
        let running = lines.next() == Some("true");
        let mounts: Vec<String> = lines
            .filter(|m| !m.is_empty())
            .map(sys::clean_slashes)
            .collect();
        for p in paths {
            let hits: Vec<&str> = mounts
                .iter()
                .filter(|m| within(p, m) || within(m, p))
                .map(String::as_str)
                .collect();
            if !hits.is_empty() {
                return Err(fail_hint(
                    format!("{p} overlaps the mounts of {ctr}: {}", hits.join(", ")),
                    "files of a mounted host folder are on the host already; name paths outside the mounts",
                ));
            }
        }
        Ok(running)
    }

    /// KP-09: creates sbx-keep/ or checks it, only for you. A symlink there would
    /// lead the copies out of the project
    fn keep_folder(&self) -> Result<String> {
        let dir = format!("{}/sbx-keep", self.root);
        if sys::is_link(&dir) {
            return Err(fail_hint(format!("{dir} is a symlink"), "move it away"));
        }
        if sys::exists(&dir) && !sys::is_dir(&dir) {
            return Err(fail_hint(format!("{dir} is not a folder"), "move it away"));
        }
        if !sys::is_dir(&dir) && fs::DirBuilder::new().mode(0o700).create(&dir).is_err() {
            let hint = format!("check that you can write to {}", self.root);
            return Err(fail_hint(format!("cannot create {dir}"), hint));
        }
        sys::chmod(&dir, 0o700).map_err(|_| {
            fail_hint(
                format!("cannot set the mode of {dir}"),
                "check that it belongs to you",
            )
        })?;
        Ok(dir)
    }

    fn keep_clean(&mut self, dir: &str) {
        for p in remove_stages(dir) {
            self.ui.warn(
                format!("cannot remove {p}"),
                "remove it by hand; the next keep also tries it",
            );
        }
    }

    /// KP-13, OUT-06: the steps that mount the copies below the agent's home;
    /// `cwd` is the folder that the user is in. A name with a character that a
    /// mount line cannot hold gets only a comment
    fn keep_next_steps(&self, cwd: &str, name: &str, paths: &[String]) -> String {
        let (mut cmds, mut skipped, mut lines) = (Vec::new(), Vec::new(), Vec::new());
        let mut made: Vec<String> = Vec::new();
        let mut top = false;
        for p in paths.iter().filter(|p| !is_image_path(p)) {
            let Some(rel) = p.strip_prefix(AGENT_HOME).and_then(|r| r.strip_prefix('/')) else {
                continue;
            };
            let copy = sh_word(&format!("sbx-keep/{name}{p}"));
            if rel.contains([':', '"', '\\', '$']) {
                skipped.push(format!(
                    "# {copy}: a mount line cannot hold ':', '\"', '\\', or '$'"
                ));
                continue;
            }
            let target = format!("mnt-home/{rel}");
            if let Some(why) = blocker(rel) {
                cmds.push(format!(
                    "# {why}; move it away first, then copy {copy} to {target}"
                ));
            } else {
                let parent = sys::parent(&target);
                if !sys::is_dir(&parent) && !made.contains(&parent) {
                    cmds.push(format!("mkdir -p {}", sh_word(&parent)));
                    made.push(parent);
                }
                cmds.push(format!("cp -a {copy} {}", sh_word(&target)));
            }
            if rel.contains('/') {
                lines.push(mount_line("#   ", rel));
            } else {
                top = true;
            }
        }
        if cmds.is_empty() && skipped.is_empty() {
            return String::new();
        }
        let run = prog();
        let mut steps = skipped;
        if !cmds.is_empty() {
            if cwd != self.root {
                steps.push(format!("cd {}", sh_word(&self.root)));
            }
            steps.push("# to mount the copies, copy them to mnt-home/:".into());
            steps.append(&mut cmds);
            if !lines.is_empty() {
                if !Path::new(MOUNTS_YAML).exists() {
                    steps.push(format!("{run} shadow compose.mounts.yaml"));
                }
                steps.push(format!("# add these lines to {MOUNTS_YAML}:"));
                steps.append(&mut lines);
            }
            if top {
                steps.push(format!("{run} config mounts"));
            }
            steps.push(format!("{run} up"));
        }
        format!("\nNext steps:\n  {}\n", steps.join("\n  "))
    }

    /// It never changes a container, mnt-home/, or the mounts file (KP-14)
    pub fn keep(&mut self, a: &KeepArgs) -> Result<()> {
        // KP-01: before any project lookup
        if a.args.is_empty() {
            print_command_help(&self.ui, &["keep"]);
            return Ok(());
        }
        let service = service(&a.service)?;
        let paths: Vec<String> = a
            .args
            .iter()
            .map(|p| container_path(service, p, a.force))
            .collect::<Result<_>>()?;
        check_unique(&paths)?;
        let cwd = sys::cwd();
        self.enter_project()?;
        self.load_config()?;
        if self.runtime()? == "docker" {
            return self.docker();
        }
        if service == "broker" && !self.broker_is_on()? {
            return Err(broker_off());
        }
        self.project_name()?;
        let ctr = format!("{}.{service}", self.name);
        // KP-06: no up or down runs during the copy
        self.acquire_lock()?;
        self.check_container_folder()?;
        let running = self.keep_running(&ctr, &paths)?;
        // KP-10: /tmp of the other services is a tmpfs. A stop deletes its files,
        // and podman cp then copies the /tmp of the image
        if service != "agent" && !running && paths.iter().any(|p| within(p, "/tmp")) {
            return Err(fail_hint(
                format!("{ctr} is not running, so its files in /tmp are gone"),
                "start it, and copy the files while it runs",
            ));
        }
        let dir = self.keep_folder()?;
        self.keep_clean(&dir);
        let copied = copy(&dir, &ctr, service, &paths);
        // also after a failure or a signal
        self.keep_clean(&dir);
        let name = copied?;

        // KP-12: the paths below the agent's home are shown relative to it
        let home = format!("{AGENT_HOME}/");
        let show: Vec<&str> = paths
            .iter()
            .map(|p| {
                p.strip_prefix(&home)
                    .filter(|_| service == "agent")
                    .unwrap_or(p)
            })
            .collect();
        self.ui.columns_for(&show, &["Copied"]);
        for (s, p) in show.iter().zip(&paths) {
            self.ui.ok(s, "Copied", &format!("sbx-keep/{name}{p}"));
        }
        self.ui.end();
        if running {
            // stopping deletes the tmpfs /tmp, the only writable folder of the others
            let hint = match service {
                "agent" => format!(
                    "for a consistent copy, run '{} stop', then the same command again",
                    prog()
                ),
                _ => "do not stop the container for a copy of /tmp; stopping deletes its files"
                    .into(),
            };
            self.ui.warn(
                format!("{ctr} is running; files that changed during the copy can be inconsistent"),
                hint,
            );
        }
        match service {
            "broker" => self.ui.warn(
                "the copy can hold a live GitHub token",
                "delete it when you no longer need it",
            ),
            "agent" => out(&self.keep_next_steps(&cwd, &name, &paths)),
            _ => {}
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn arguments_become_container_paths() {
        for (service, arg, want) in [
            ("agent", "a//./b/", "/home/vscode/a/b"),
            ("agent", "~/x", "/home/vscode/x"),
            ("agent", "/tmp/x", "/tmp/x"),
            ("proxy", "/tmp/./x", "/tmp/x"),
        ] {
            assert_eq!(container_path(service, arg, false).unwrap(), want, "{arg}");
        }
        for (service, arg) in [
            ("agent", "../x"),
            ("agent", "/"),
            ("agent", "/proc/1"),
            ("agent", "~"),
            ("agent", ".config"),
            ("agent", "a*"),
            ("agent", "a\nb"),
            ("broker", "x"),
        ] {
            assert!(container_path(service, arg, false).is_err(), "{arg}");
        }
        assert!(container_path("agent", ".config", true).is_ok());
    }

    #[test]
    fn overlaps_and_globs() {
        let v = |a: &[&str]| a.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert!(check_unique(&v(&["/a", "/ab", "/b"])).is_ok());
        assert!(check_unique(&v(&["/a/b", "/x", "/a"])).is_err());
        assert_eq!(escape(r"/a[1]?\"), r"/a\[1\]\?\\");
    }
}
