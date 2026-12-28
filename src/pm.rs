//! The commands of the Podman runtime: build, up, ps, stop, start, down,
//! proxy-restart, broker-restart, broker-check, and test

use std::collections::BTreeMap;
use std::process::{Command, Stdio};

use crate::app::{App, prog};
use crate::broker::{self, Preflight, in_range};
use crate::cli::{BrokerRun, RunCmd};
use crate::error::{Error, Result, fail, fail_hint};
use crate::images::{Image, Mode};
use crate::sys::{self, re};

/// The settings and the environment of a Compose run
#[derive(Default)]
pub struct Runtime {
    pub broker: bool,
    /// stop, down, and ps must work with a broken setup: they ignore working_dir
    /// (WS-02) and run without an override that cannot be written (BI-03)
    pub lax: bool,
    /// [agent] working_dir and its host folder below the root; empty when unset
    pub working_dir: String,
    pub work_rel: String,
    pub images: Vec<Image>,
    /// What Compose and the acceptance tests get besides the caller's environment
    pub env: BTreeMap<String, String>,
    /// Holds the generated override; removed when dropped
    pub override_dir: Option<tempfile::TempDir>,
    pub settings: broker::Settings,
    /// The bound of the proxy health wait in seconds
    pub proxy_timeout: u64,
    /// WS-08: what is mounted in the agent as its global Git config
    pub git_mount: Option<String>,
}

/// The table of ps: a locked image shows its whole digest, so the default table
/// is too wide; without "sha256:", 36 characters keep our image names and 7 of
/// the digest
const PS_TABLE: &str = r#"table {{.Name}}\t{{printf "%.36s" (join (split .Image "sha256:") "")}}\t{{.Service}}\t{{.RunningFor}}\t{{.Status}}\t{{.Ports}}"#;

impl App {
    /// Forwards a top-level command to the configured runtime
    pub fn run_runtime(&mut self, cmd: &RunCmd) -> Result<()> {
        self.load_config()?;
        self.load_project_config()?;
        match self.runtime()?.as_str() {
            "docker" => self.docker(),
            _ => self.podman(cmd),
        }
    }

    pub fn docker(&self) -> Result<()> {
        // IM-03: the message stays whole, as the e2e of spec-gh-test matches it
        Err(fail_hint(
            "dk (Docker) is not implemented yet; see INSTRUCTIONS.md",
            format!(
                "use '{} pm <command>' with podman; dk is not implemented",
                prog()
            ),
        ))
    }

    pub fn podman(&mut self, cmd: &RunCmd) -> Result<()> {
        self.load_config()?;
        let manifest = self.load_context()?;
        if !sys::has("docker-compose") {
            return Err(fail_hint("docker-compose not found", self.tool_fix()));
        }
        self.rt.lax = matches!(cmd, RunCmd::Stop(_) | RunCmd::Down(_) | RunCmd::Ps(_));
        if !self.rt.lax {
            self.check_working_dir()?;
        }
        let changes = matches!(
            cmd,
            RunCmd::Up(_)
                | RunCmd::Start(_)
                | RunCmd::BrokerRestart(_)
                | RunCmd::Stop(_)
                | RunCmd::Down(_)
        );
        // the project is known: the lock comes before any preflight, also with the
        // broker off, so that such a command cannot race a broker-on one
        if changes {
            self.acquire_lock()?;
        }
        // CM-11: before any change; ps only lists the containers
        if !matches!(cmd, RunCmd::Ps(_)) {
            self.check_container_folder()?;
        }
        // checked before any Compose command; plain down ignores the setting
        let mut down_timeout = None;
        if let RunCmd::Down(a) = cmd
            && a.now
        {
            let v = self.setting("project", "down_now_timeout");
            down_timeout = Some(in_range(&v, 1, 3600).ok_or_else(|| {
                fail_hint(
                    format!("down_now_timeout '{v}' is invalid"),
                    "use whole seconds from 1 to 3600",
                )
            })?);
        }
        self.rt.broker = match cmd {
            // a broker must stay stoppable (it revokes its token), so an invalid
            // value counts as on, and one started earlier keeps its key in memory
            RunCmd::Stop(_) | RunCmd::Down(_) => {
                self.setting("broker", "enabled") != "off"
                    || container_exists(&format!("{}.broker", self.name))?
            }
            _ => self.broker_is_on()?,
        };
        let none = BrokerRun::default();
        let run = match cmd {
            RunCmd::Up(a) => &a.run,
            RunCmd::Start(a) | RunCmd::BrokerRestart(a) => &a.run,
            _ => &none,
        };
        if !self.rt.broker {
            if matches!(cmd, RunCmd::BrokerRestart(_) | RunCmd::BrokerCheck(_)) {
                return Err(broker_off());
            }
            if run.is_given() {
                self.ui.warn(
                    "--max-runtime and --revoke-grace have no effect with the broker off",
                    "leave them out, or set enabled = \"on\" in [broker]",
                );
            }
        }
        let mut stale_mode = String::new();
        match cmd {
            RunCmd::Up(_) => {
                if let Some((msg, hint)) = self.base_version_problem(&manifest) {
                    self.ui.warn(format!("sbx-base/ {msg}"), hint);
                }
                // the keys and files of layout v2, before the settings checks
                self.check_working_dir_host()?;
                stale_mode = self.stale_mode()?;
                self.check_choices()?;
                self.resolve_images(Mode::Check)?;
                self.check_shadow_files()?;
                self.check_mounts()?;
            }
            RunCmd::Start(_) => self.check_working_dir_host()?,
            RunCmd::Build(_) => self.resolve_images(Mode::Build)?,
            _ => {}
        }
        self.check_run_settings(cmd, run)?;
        // ST-02: after the settings checks, before any compose command
        if matches!(cmd, RunCmd::Up(_)) {
            self.check_stale(&stale_mode)?;
        }
        // BI-04, BI-05: build and up --build need a service with a build key
        let up_build = matches!(cmd, RunCmd::Up(a) if a.build);
        let mut build = Vec::new();
        if up_build || matches!(cmd, RunCmd::Build(_)) {
            build = self.build_services()?;
        }
        // broker-check only reports; it does not start the socket service
        self.export_compose_env(!matches!(cmd, RunCmd::BrokerCheck(_)))?;
        if let RunCmd::Up(a) = cmd {
            self.up_invariants(a.r#unsafe)?;
        }
        // TODO(v10): remove with remove_renamed_containers
        if changes {
            self.remove_renamed_containers()?;
        }
        match cmd {
            RunCmd::Build(a) => {
                let mut c = self.compose(["build"]);
                c.args(a.pull.then_some("--pull")).args(build);
                sys::must(c)
            }
            RunCmd::Up(_) => {
                if self.rt.broker {
                    self.broker_up(run, up_build)?;
                } else {
                    self.proxy_up(up_build)?;
                }
                let mut c = self.compose(["up", "-d"]);
                c.args(up_build.then_some("--build"));
                sys::must(c)?;
                self.check_agent_git()?;
                self.set_relative_worktrees()?;
                self.set_git_identity()
            }
            RunCmd::Ps(_) => sys::must(self.compose(["ps", "-a", "--format", PS_TABLE])),
            RunCmd::Stop(_) => sys::must(self.compose(["stop"])),
            RunCmd::Start(_) => {
                if self.rt.broker {
                    self.broker_start(run)?;
                } else {
                    self.proxy_start()?;
                }
                sys::must(self.compose(["start"]))
            }
            RunCmd::BrokerRestart(_) => self.broker_restart(),
            RunCmd::BrokerCheck(_) => self.broker_check(),
            RunCmd::Down(_) => {
                let mut c = self.compose(["down", "-v"]);
                if let Some(t) = down_timeout {
                    if self.rt.broker {
                        self.ui.warn(
                            "down --now can stop the broker before it revokes its token",
                            format!(
                                "run '{} down' without --now to let the broker revoke it",
                                prog()
                            ),
                        );
                    }
                    c.args(["--timeout", &t.to_string()]);
                }
                sys::must(c)
            }
            RunCmd::ProxyRestart(_) => self.proxy_restart(),
            RunCmd::Test(_) => self.run_acceptance(),
        }
    }

    /// The settings that the command needs; a broken one ends it
    fn check_run_settings(&mut self, cmd: &RunCmd, run: &BrokerRun) -> Result<()> {
        let on = self.rt.broker;
        let (proxy, broker) = match cmd {
            RunCmd::Up(_) | RunCmd::Start(_) => (true, on.then_some(Preflight::Full)),
            RunCmd::BrokerRestart(_) => (false, Some(Preflight::Full)),
            RunCmd::BrokerCheck(_) => (false, Some(Preflight::No)),
            // the placeholders of Settings::default
            _ => return Ok(()),
        };
        if self.check_settings(proxy, broker, run)? {
            Ok(())
        } else {
            Err(Error::Exit(1))
        }
    }

    // --- the proxy ---

    /// Polls the health of the proxy before the broker or the agent is used, for
    /// at most proxy_timeout seconds; compose would wait without a bound
    fn wait_proxy(&self) -> Result<()> {
        let limit = self.rt.proxy_timeout;
        let deadline = sys::now() + limit as i64;
        loop {
            let mut c = Command::new("podman");
            c.args(["healthcheck", "run", &format!("{}.proxy", self.name)])
                .stdin(Stdio::null());
            if sys::capture(c)?.code == 0 {
                return Ok(());
            }
            if sys::now() >= deadline {
                return Err(fail_hint(
                    format!("the proxy is not healthy within {limit}s"),
                    format!(
                        "see 'podman logs {}.proxy', or raise proxy_timeout",
                        self.name
                    ),
                ));
            }
            sys::sleep(1)?;
        }
    }

    /// Starts the proxy (up) and waits for its health; `build` builds first (BI-05)
    pub fn proxy_up(&mut self, build: bool) -> Result<()> {
        let mut c = self.compose(["up", "-d"]);
        c.args(build.then_some("--build")).arg("proxy");
        sys::must(c)?;
        self.wait_proxy()
    }

    /// Starts the proxy (start) and waits for its health
    pub fn proxy_start(&mut self) -> Result<()> {
        sys::must(self.compose(["start", "proxy"]))?;
        self.wait_proxy()
    }

    /// Checks the effective squid.conf with squid in the proxy image, then
    /// recreates the proxy: restart would keep the mount source of the old file (a
    /// new or removed shadow)
    fn proxy_restart(&mut self) -> Result<()> {
        let image = self.compose_image("proxy")?;
        let file = self.resolve("squid.conf")?;
        let mut c = Command::new("podman");
        c.args(["run", "--rm", "--user", "13:13", "--cap-drop=ALL"])
            .args([
                "--security-opt=no-new-privileges",
                "--network=none",
                "--http-proxy=false",
                "-v",
            ])
            .arg(format!("{}/{file}:/c.conf:ro", self.root))
            .args([&image, "squid", "-k", "parse", "-f", "/c.conf"]);
        if sys::run(c)? != 0 {
            return Err(fail(format!("{file} check failed; proxy not restarted")));
        }
        sys::must(self.compose(["up", "-d", "--no-deps", "--force-recreate", "proxy"]))
    }

    /// CM-07: runs the effective acceptance.sh (RS-02) with bash
    fn run_acceptance(&mut self) -> Result<()> {
        let mounts = self.resolve("compose.mounts.yaml")?;
        let mounts = self.read_mounts(&mounts, true)?;
        let targets: String = mounts
            .targets()
            .map(|t| format!("/home/vscode/{t}\n"))
            .collect();
        let mut c = Command::new("bash");
        c.arg(self.resolve_abs("acceptance.sh")?);
        self.with_env(&mut c);
        // RS-07: SBX_WORKING_DIR is empty when [agent] working_dir is unset
        c.env("SBXI_MOUNT_TARGETS", targets)
            .env("COMPOSE", "docker-compose")
            .env("SBX_WORKING_DIR", &self.rt.working_dir);
        if self.rt.broker {
            c.env("SBXI_BROKER", "on");
        }
        if let Some(path) = sys::gnu_path() {
            c.env("PATH", path);
        }
        sys::must(c)
    }

    /// Removes containers left by the old socket-owner and token-broker names.
    /// Compose treats them as orphans and does not remove them itself.
    // TODO(v10): remove this function and its call
    fn remove_renamed_containers(&self) -> Result<()> {
        for service in ["socket-owner", "token-broker"] {
            let old = format!("{}.{service}", self.name);
            if !container_exists(&old)? {
                continue;
            }
            let quiet = |args: &[&str]| {
                let mut c = Command::new("podman");
                c.args(args).arg(&old).stdin(Stdio::null());
                sys::capture(c)
            };
            quiet(if service == "token-broker" {
                &["stop", "--time", "60"]
            } else {
                &["stop"]
            })?;
            // not rm -f, which can kill the broker before it revokes its tokens
            if quiet(&["rm"])?.code != 0 {
                return Err(fail_hint(
                    format!("cannot remove old container {old}"),
                    format!(
                        "run 'podman stop --time 60 {old}' and 'podman rm {old}', then run the command again"
                    ),
                ));
            }
        }
        Ok(())
    }

    // --- the agent after up ---

    fn check_agent_git(&mut self) -> Result<()> {
        let mut c = self.compose(["exec", "-T", "agent", "git", "--version"]);
        c.stdin(Stdio::null());
        let o = sys::capture(c)?;
        match sys::first_match(re!(r"[0-9]+\.[0-9]+"), &o.out).filter(|_| o.code == 0) {
            None => self.ui.warn(
                "could not check Git in the agent",
                format!("run '{} exec git --version' to see why", prog()),
            ),
            Some(v) if !sys::version_ge(&v, "2.48") => self.ui.warn(
                format!(
                    "Git in the agent is older than 2.48 ({}); relative worktrees fail there",
                    o.out.trim_end()
                ),
                "use an agent image with Git 2.48 or later, or set relative_worktrees = \"off\" in [project]",
            ),
            Some(_) => {}
        }
        Ok(())
    }

    /// Runs git in the agent and returns its exit status; its errors stay visible
    fn agent_git(&self, args: &[&str]) -> Result<i32> {
        let mut c = self.compose(["exec", "-T", "agent", "git"]);
        c.args(args).stdin(Stdio::null()).stdout(Stdio::null());
        sys::run(c)
    }

    /// WS-04, AD-69: after the agent is up, sets worktree.useRelativePaths in the
    /// repos without it. The setting turns on a repo extension that host Git
    /// before 2.48 refuses, so then nothing is set. Only warns, never fails
    fn set_relative_worktrees(&mut self) -> Result<()> {
        let repos = self.repos_without_relpaths()?;
        if repos.is_empty() {
            return Ok(());
        }
        let v = sys::tool_version("git");
        if !sys::version_ge(&v, "2.48") {
            let v = if v.is_empty() {
                "of unknown version"
            } else {
                &v
            };
            self.ui.warn(
                format!("host git {v} is older than 2.48; worktree.useRelativePaths not set, so worktrees will not resolve in the container"),
                "install Git 2.48 or later on the host",
            );
            return Ok(());
        }
        // OUT-10 WS-04: a status line per repo, in columns set up front
        let objects: Vec<String> = repos
            .iter()
            .map(|r| format!("mnt-workspaces/{r}/"))
            .collect();
        self.ui.columns_for(&objects, &[]);
        for (r, object) in repos.iter().zip(&objects) {
            let repo = format!("/workspaces/{r}");
            if self.agent_git(&["-C", &repo, "config", "worktree.useRelativePaths", "true"])? == 0 {
                self.ui.ok(object, "Set", "worktree.useRelativePaths");
            } else {
                self.ui.warn(
                    format!("could not set worktree.useRelativePaths in mnt-workspaces/{r}; worktrees will not resolve in the container"),
                    format!("run 'git -C {}/{r} config worktree.useRelativePaths true'", self.ws_dir()),
                );
            }
        }
        Ok(())
    }

    /// WS-08, AD-79: after the agent is up, sets its global Git identity for
    /// git_author host or app. A mounted Git config is the user's own file, so it
    /// stays as it is. Only warns, never fails
    fn set_git_identity(&mut self) -> Result<()> {
        let mode = self.setting("agent", "git_author");
        if mode == "none" {
            return Ok(());
        }
        if let Some(m) = self.rt.git_mount.clone() {
            let details = format!("{m} is mounted; set user.name and user.email there");
            self.ui.line(
                crate::ui::Kind::Skip,
                "git identity",
                "Skipped",
                &details,
                "",
            );
            return Ok(());
        }
        let (mut set, mut failed) = (false, false);
        let again = format!("run '{} up' again", prog());
        for (key, value) in self.git_identity(&mode)? {
            let name = format!("user.{key}");
            if value.is_empty() {
                // RV-10: no old value stays; Git exits 5 when it was not set
                let code = self.agent_git(&["config", "--global", "--unset-all", &name])?;
                if code != 0 && code != 5 {
                    self.ui.warn(
                        format!("could not remove {name} from the agent"),
                        again.clone(),
                    );
                }
            } else if self.agent_git(&["config", "--global", &name, &value])? == 0 {
                set = true;
            } else {
                failed = true;
                self.ui
                    .warn(format!("could not set {name} in the agent"), again.clone());
            }
        }
        if set && !failed {
            self.ui.ok("git identity", "Set", &mode);
        }
        Ok(())
    }
}

/// The error of a command that needs the broker while it is off
pub fn broker_off() -> Error {
    fail_hint(
        "the broker is off",
        "set [broker] enabled = \"on\" in sbxctr.toml or config.toml",
    )
}

/// Whether Podman has the container; false without Podman
fn container_exists(name: &str) -> Result<bool> {
    let mut c = Command::new("podman");
    c.args(["container", "exists", name]).stdin(Stdio::null());
    Ok(sys::has("podman") && sys::capture(c)?.code == 0)
}
