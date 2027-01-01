//! doctor: checks the tools and settings of this host; starts nothing (CMD-10)

use std::process::Command;

use crate::app::{App, Report};
use crate::config::{self, Scope};
use crate::container::{AGENT, PROXY};
use crate::definitions::{self, File};
use crate::error::{Error, Result};
use crate::images::{PODMAN_MIN, podman_version};
use crate::isolation::Isolation;
use crate::sys::{self, env, install_fix, known, version_ge};
use crate::ui::{Kind, outln};

impl App {
    fn check_failed(&mut self, object: &str, word: &str, details: &str, hint: &str) {
        self.ui.line(Kind::Err, object, word, details, hint);
        self.ui.failed = true;
    }

    /// A required tool, with its lowest version if it has one
    fn check_tool(&mut self, name: &str, floor: Option<&str>) -> Result<()> {
        let or_later = floor.map(|f| format!(" {f} or later")).unwrap_or_default();
        let fix = install_fix(&format!("{name}{or_later}"));
        if !sys::has(name) {
            let details = floor
                .map(|_| format!("needs{or_later}"))
                .unwrap_or_default();
            self.check_failed(name, "Missing", &details, &fix);
            return Ok(());
        }
        let v = if name == "podman" {
            podman_version()?
        } else {
            sys::tool_version(name)
        };
        match floor {
            None => self.ui.ok(name, "OK", known(&v)),
            Some(f) => {
                let details = format!("{} (needs{or_later})", known(&v));
                match version_ge(&v, f) {
                    true => self.ui.ok(name, "OK", &details),
                    false => self.check_failed(name, "Outdated", &details, &fix),
                }
            }
        }
        Ok(())
    }

    fn skipped(&mut self, name: &str) {
        self.ui
            .line(Kind::Skip, name, "Skipped", "optional, not found", "");
    }

    fn check_optional(&mut self, name: &str) -> Result<()> {
        if !sys::has(name) {
            self.skipped(name);
            return Ok(());
        }
        self.check_tool(name, None)
    }

    /// CM-10: git must exist; older than 2.48 only warns, since only relative
    /// worktrees (worktree.useRelativePaths) need it
    fn check_git(&mut self) {
        if !sys::has("git") {
            return self.check_failed("git", "Missing", "", &install_fix("git"));
        }
        let v = sys::tool_version("git");
        if version_ge(&v, "2.48") {
            return self.ui.ok(
                "git",
                "OK",
                &format!("{v} (2.48 or later for relative worktrees)"),
            );
        }
        let details = format!("{} (relative worktrees need 2.48 or later)", known(&v));
        self.ui.line(
            Kind::Warn,
            "git",
            "Outdated",
            &details,
            &install_fix("git 2.48 or later"),
        );
    }

    /// Bash runs acceptance.sh of the base for the command test, and only that;
    /// macOS ships Bash 3.2, which lacks its mapfile
    fn check_bash(&mut self) {
        if !sys::has("bash") {
            return self.skipped("bash");
        }
        let v = sys::tool_version("bash");
        let v: String = v.splitn(3, '.').take(2).collect::<Vec<_>>().join(".");
        if version_ge(&v, "4") {
            return self.ui.ok("bash", "OK", &v);
        }
        let details = format!("{} (the command test needs 4 or later)", known(&v));
        self.ui.line(
            Kind::Warn,
            "bash",
            "Outdated",
            &details,
            &install_fix("bash 4 or later"),
        );
    }

    /// The GNU find that acceptance.sh of the base needs for the command test; the
    /// tools of Homebrew count (MAC-02). Untested on macOS (MAC-06)
    fn check_gnu_find(&mut self) -> Result<()> {
        let mut c = Command::new("find");
        c.args(["/", "-maxdepth", "0", "-printf", ""]);
        if let Some(path) = sys::gnu_path() {
            c.env("PATH", path);
        }
        if sys::capture(c)?.code == 0 {
            self.ui.ok("GNU tools", "OK", "find -printf");
        } else {
            let details = "find -printf, for the command test";
            self.ui.line(
                Kind::Warn,
                "GNU tools",
                "Missing",
                details,
                "install findutils with Homebrew",
            );
        }
        Ok(())
    }

    /// timeout of GNU coreutils 9: another one warns; the bats tests need it, as
    /// uutils 0.10 timeout 0 does not forward TERM (docs/tech-debt.md, TD-10)
    fn check_timeout(&mut self) -> Result<()> {
        if !sys::has("timeout") {
            self.skipped("timeout");
            return Ok(());
        }
        let mut c = Command::new("timeout");
        c.arg("--version");
        let o = sys::capture(c)?.out;
        let v = o.lines().next().unwrap_or_default();
        if v.starts_with("timeout (GNU coreutils) 9") {
            self.ui
                .ok("timeout", "OK", v.trim_start_matches("timeout "));
            return Ok(());
        }
        let v = if v.is_empty() {
            String::new()
        } else {
            format!(" ({v})")
        };
        let details = format!("not GNU coreutils 9{v}");
        self.ui.line(
            Kind::Warn,
            "timeout",
            "Missing",
            &details,
            &install_fix("GNU coreutils 9"),
        );
        Ok(())
    }

    /// Untested on macOS (MAC-06)
    fn check_mac(&mut self, runtime: &str) -> Result<()> {
        if runtime == "docker" {
            self.ui.line(
                Kind::Skip,
                "podman machine",
                "Skipped",
                "runtime is docker",
                "",
            );
            return Ok(());
        }
        let mut c = Command::new("podman");
        c.args(["machine", "inspect", "--format", "{{.State}}"]);
        if sys::has("podman") && sys::capture(c)?.out.trim() == "running" {
            self.ui.ok("podman machine", "OK", "running");
        } else {
            self.check_failed(
                "podman machine",
                "Error",
                "not running",
                "run 'podman machine start'",
            );
        }
        Ok(())
    }

    /// The runtimes that isolation in [agent] and [proxy] needs (AD-106, AD-107)
    fn check_runtime_tools(&mut self) -> Result<()> {
        // a wrong value belongs to config validate
        let mut asked: Vec<Isolation> = [AGENT, PROXY]
            .into_iter()
            .filter_map(|role| self.isolation(role).ok())
            .filter(|i| *i != Isolation::Container)
            .collect();
        asked.dedup();
        for i in asked {
            if sys::is_mac() {
                let details = format!("isolation = \"{}\" works on Linux only", i.name());
                let hint = "remove isolation from [agent] and [proxy]";
                self.check_failed(i.name(), "Error", &details, hint);
                continue;
            }
            for n in i.needs()? {
                match n.state {
                    Ok(v) => self.ui.ok(n.name, "OK", &v),
                    Err((why, hint)) => {
                        let details = format!("needed for isolation = \"{}\"; {why}", i.name());
                        self.check_failed(n.name, "Missing", &details, &hint);
                    }
                }
            }
        }
        Ok(())
    }

    fn check_linux(&mut self) {
        if sys::has("systemctl") {
            self.ui.ok("systemctl", "OK", "");
        } else {
            let hint = "use a host with systemd, which starts podman.socket";
            self.check_failed("systemctl", "Missing", "", hint);
        }
        if env("XDG_RUNTIME_DIR").is_some() {
            self.ui.ok("XDG_RUNTIME_DIR", "OK", "");
        } else {
            let hint = "log in as this user, not with su or sudo";
            self.check_failed("XDG_RUNTIME_DIR", "Missing", "not set", hint);
        }
    }

    /// The config decides only whether Podman is needed (PV-05); its problems
    /// belong to config validate, so it is read quietly. Only a file that is not
    /// valid TOML is reported, as its runtime is unknown then
    pub fn doctor(&mut self) -> Result<()> {
        self.load_config_as(Report::Quiet)?;
        let runtime = self.setting("project", "runtime");
        outln(&crate::show::version_line());
        // one column layout for the status lines of all sections (OUT-01)
        self.ui.hold();
        self.ui.text("required");
        let mut files = vec![(config::user_config_path(), Scope::User)];
        if self.find_root_quiet() {
            files.push((self.project_file(), Scope::Project));
        }
        for (f, scope) in files {
            if let Some(w) = config::syntax_error(&f, scope) {
                self.check_failed(&w.place, "Error", &w.text, &w.hint);
            }
        }
        if runtime == "docker" {
            self.check_optional("podman")?;
        } else {
            self.check_tool("podman", Some(PODMAN_MIN))?;
        }
        self.check_runtime_tools()?;
        self.check_git();
        let place = self.credential_place();
        // a file that only opens hosts needs no age; one that is wrong may need it
        let credentials = definitions::names(&place.enabled).iter().any(|n| {
            !matches!(
                definitions::load(&self.root, &place.enabled, n),
                Ok(File::Open(_))
            )
        });
        if credentials {
            self.check_tool("age", None)?;
        }
        if sys::is_mac() {
            self.check_mac(&runtime)?;
        } else {
            self.check_linux();
        }
        self.ui.text("optional");
        self.check_bash();
        if sys::is_mac() {
            self.check_gnu_find()?;
        }
        if !credentials {
            self.check_optional("age")?;
        }
        self.check_optional("shellcheck")?;
        self.check_optional("bats")?;
        self.check_timeout()?;
        self.ui.text("info");
        self.ui.text(&format!("swap: {}", swap_info()?));
        self.ui.end();
        if self.ui.failed {
            Err(Error::Exit(1))
        } else {
            Ok(())
        }
    }
}

/// The encryption state of the swap (CMD-11). The macOS part is untested (MAC-06)
fn swap_info() -> Result<String> {
    if sys::is_mac() {
        let mut c = Command::new("sysctl");
        c.args(["-n", "vm.swapusage"]);
        let o = sys::capture(c)?;
        return Ok(match o.code {
            0 if o.out.contains("(encrypted)") => "encrypted",
            0 => "not encrypted",
            _ => "unknown",
        }
        .into());
    }
    if !sys::is_linux() {
        return Ok("unknown".into());
    }
    let root = sys::test_root();
    let Ok(swaps) = sys::read(&format!("{root}/proc/swaps")) else {
        return Ok("unknown".into());
    };
    let mut kinds: Vec<&str> = Vec::new();
    for dev in swaps
        .lines()
        .skip(1)
        .filter_map(|l| l.split_whitespace().next())
    {
        let kind = if dev.starts_with("/dev/zram") {
            "zram (in memory)"
        } else if dm_uuid(&root, dev).is_some_and(|u| u.starts_with("CRYPT-")) {
            "encrypted"
        } else {
            // also a plain LVM volume, which can lie on a LUKS volume
            "encryption unknown"
        };
        if !kinds.contains(&kind) {
            kinds.push(kind);
        }
    }
    Ok(if kinds.is_empty() {
        "no swap".into()
    } else {
        kinds.join(", ")
    })
}

/// The UUID of a device mapper device, /dev/dm-<n> or /dev/mapper/<name>
fn dm_uuid(root: &str, dev: &str) -> Option<String> {
    let block = format!("{root}/sys/block");
    let read = |d: &str, f: &str| sys::read(&format!("{block}/{d}/dm/{f}")).ok();
    let d = match dev.strip_prefix("/dev/mapper/") {
        Some(name) => sys::names(&block).into_iter().find(|d| {
            d.starts_with("dm-") && read(d, "name").is_some_and(|n| n.trim_end() == name)
        })?,
        None => dev
            .strip_prefix("/dev/")
            .filter(|d| d.starts_with("dm-"))?
            .to_string(),
    };
    read(&d, "uuid")
}
