//! The commands of the Podman runtime: build, up, ps, stop, start, down,
//! proxy-restart, and test

use std::process::{Command, Stdio};

use crate::app::{App, prog};
use crate::cli::RunCmd;
use crate::container::{AGENT, podman_out};
use crate::error::{Result, fail_hint};
use crate::images::{Image, Mode};
use crate::sys::{self, re, real, sh_word};

/// The last word of the command of an agent in a microVM, which makes its start script set
/// worktree.useRelativePaths
pub const RELATIVE: &str = "relative";

/// The settings of a run
#[derive(Default)]
pub struct Runtime {
    /// [agent] working_dir; empty when unset
    pub working_dir: String,
    pub images: Vec<Image>,
    /// The bound of the proxy health wait in seconds
    pub proxy_timeout: u64,
    /// The answers that up got as options: make the shared proxy new although other
    /// agents use it, and pull a newer image for it
    pub allow_proxy_restart: bool,
    pub allow_proxy_pull: bool,
    /// Whether the agent ran already before up
    pub agent_ran: bool,
}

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
        // the project is known: the lock comes before any check
        if matches!(
            cmd,
            RunCmd::Up(_)
                | RunCmd::Start(_)
                | RunCmd::Stop(_)
                | RunCmd::Down(_)
                | RunCmd::ProxyRestart(_)
        ) {
            self.acquire_lock()?;
        }
        // CM-11: before any change; ps only lists the containers
        if !matches!(cmd, RunCmd::Ps(_)) {
            self.check_container_folder()?;
        }
        match cmd {
            RunCmd::Ps(_) => self.containers_ps(),
            RunCmd::Stop(_) => self.containers_stop(),
            RunCmd::Down(a) => {
                let mut timeout = None;
                // plain down ignores the setting
                if a.now {
                    let v = self.setting("project", "down_now_timeout");
                    timeout = Some(sys::in_range(&v, 1, 3600).ok_or_else(|| {
                        fail_hint(
                            format!("down_now_timeout '{v}' is invalid"),
                            "use whole seconds from 1 to 3600",
                        )
                    })?);
                }
                self.containers_down(timeout)
            }
            RunCmd::Start(_) => {
                self.check_working_dir()?;
                self.check_working_dir_host()?;
                self.check_proxy_timeout()?;
                self.check_runtimes()?;
                let credentials = self.check_credentials()?;
                self.ready_ca()?;
                self.containers_start(&credentials)?;
                self.provision_agent(&credentials, None)?;
                self.hint_attach()
            }
            RunCmd::Build(a) => {
                self.resolve_images(Mode::Build)?;
                for i in self.build_services()? {
                    self.build_image(&i, a.pull)?;
                }
                Ok(())
            }
            RunCmd::ProxyRestart(_) => {
                self.check_proxy_timeout()?;
                self.check_runtimes()?;
                self.resolve_images(Mode::Check)?;
                let (files, credentials) = self.check_proxy_settings()?;
                self.proxy_restart(&files, &credentials, None)
            }
            RunCmd::Test(_) => {
                self.check_working_dir()?;
                self.run_acceptance()
            }
            RunCmd::Up(a) => {
                self.rt.allow_proxy_restart = a.allow_proxy_restart;
                self.rt.allow_proxy_pull = a.allow_proxy_pull;
                if let Some((msg, hint)) = self.base_version_problem(&manifest) {
                    self.ui.warn(format!("sbx-base/ {msg}"), hint);
                }
                self.check_working_dir()?;
                self.check_working_dir_host()?;
                let stale_mode = self.stale_mode()?;
                self.check_choices()?;
                self.resolve_images(Mode::Check)?;
                self.check_shadow_files()?;
                self.check_runtimes()?;
                self.check_mounts()?;
                self.check_protected()?;
                self.check_proxy_timeout()?;
                let (files, credentials) = self.check_proxy_settings()?;
                // ST-02: after the settings checks, before any change
                self.check_stale(&stale_mode)?;
                // BI-05: up --build needs a service with a build key
                if a.build {
                    self.build_services()?;
                }
                self.ready_ca()?;
                self.containers_up(a.build, &files, &credentials)?;
                if self.isolation(AGENT)?.has_exec() {
                    self.check_agent_git()?;
                }
                self.set_relative_worktrees()?;
                self.set_git_identity()?;
                self.provision_agent(&credentials, None)?;
                self.ui.end();
                self.hint_attach()?;
                Ok(())
            }
        }
    }

    /// CM-07: runs the effective acceptance.sh (RS-02) with bash
    fn run_acceptance(&mut self) -> Result<()> {
        let targets: String = self
            .mounts()?
            .targets()
            .map(|t| format!("{}/{t}\n", crate::mounts::AGENT_HOME))
            .collect();
        let mut c = Command::new("bash");
        // RS-07: SBX_WORKING_DIR is empty when [agent] working_dir is unset
        c.arg(format!("{}/{}", self.root, self.resolve("acceptance.sh")?))
            .env("SBXI_NAME", &self.name)
            .env("SBXI_PROXY", self.service_container("proxy")?)
            .env("SBXI_MOUNT_TARGETS", targets)
            .env("SBX_WORKING_DIR", &self.rt.working_dir);
        if let Some(path) = sys::gnu_path() {
            c.env("PATH", path);
        }
        sys::must(c)
    }

    /// LY-05: the agent never sees sbx-base/, sbx-local/, sbxctr.toml, or the user
    /// config, also not through a symlink in the place of a mount folder
    pub fn check_protected(&mut self) -> Result<()> {
        let user = crate::config::user_config_path();
        let protected = [
            self.base_dir(),
            self.local_dir(),
            self.project_file(),
            // it holds the same keys as sbxctr.toml; it may not exist
            sys::parent(&user),
            user,
        ]
        .map(|p| real(&p));
        for (dir, name) in [
            (self.ws_dir(), "mnt-workspaces/"),
            (self.mounts_dir(), "mnt-home/"),
        ] {
            let r = real(&dir);
            if protected.iter().any(|p| sys::overlaps(&r, p)) {
                self.ui.problem(
                    format!("{name} is {r}, which contains or is inside the config of the sandbox"),
                    "make it a folder of its own",
                )?;
            }
        }
        Ok(())
    }

    // --- the agent after up ---

    fn check_agent_git(&mut self) -> Result<()> {
        let o = sys::capture(self.agent_exec(&["git", "--version"]))?;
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
        let mut c = self.agent_exec(&["git"]);
        c.args(args).stdout(Stdio::null());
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
            let v = sys::known(&v);
            self.ui.warn(
                format!("host git {v} is older than 2.48; worktree.useRelativePaths not set, so worktrees will not resolve in the container"),
                "install Git 2.48 or later on the host",
            );
            return Ok(());
        }
        let has_exec = self.isolation(AGENT)?.has_exec();
        if !has_exec && !self.rt.agent_ran && self.start_sets_repos()? {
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
            if has_exec
                && self.agent_git(&["-C", &repo, "config", "worktree.useRelativePaths", "true"])?
                    == 0
            {
                self.ui.ok(object, "Set", "worktree.useRelativePaths");
            } else {
                self.ui.warn(
                    format!("could not set worktree.useRelativePaths in mnt-workspaces/{r}; worktrees will not resolve in the container"),
                    format!(
                        "run 'git -C {} config worktree.useRelativePaths true'",
                        sh_word(&format!("{}/{r}", self.ws_dir()))
                    ),
                );
            }
        }
        Ok(())
    }

    /// The main process of an agent without exec: it sets what up sets in others with
    /// git config, and then becomes the login shell of the one terminal. Another identity
    /// makes the agent new
    pub fn shell_command(&mut self) -> Result<Vec<String>> {
        const START: &str = r#"repos=$1; shift; while [ $# -gt 1 ]; do if [ -n "$2" ]; then git config --global "$1" "$2"; else git config --global --unset-all "$1"; fi; shift 2; done; if [ "$repos $1" = "on relative" ]; then for g in /workspaces/*/.git /workspaces/.[!.]*/.git; do [ ! -e "$g" ] || git -C "${g%/.git}" config worktree.useRelativePaths true; done; fi; exec bash -l"#;
        // the setting counts, and the version of Git on the host does not: see late
        let repos = self.setting("project", "relative_worktrees");
        let mut command: Vec<String> = ["bash", "-c", START, "sbxctr", &repos]
            .map(String::from)
            .to_vec();
        // a mounted Git config is the user's own file
        if self.git_mount()?.is_some() {
            return Ok(command);
        }
        let mode = self.setting("agent", "git_author");
        if mode != "none" {
            for (key, value) in self.git_identity(&mode)? {
                command.extend([format!("user.{key}"), value]);
            }
        }
        Ok(command)
    }

    /// Whether the agent was made with that: not when Git on the host was older then
    fn start_sets_repos(&self) -> Result<bool> {
        let agent = self.container(AGENT);
        let words = podman_out(
            [
                "inspect",
                "--type=container",
                "--format={{json .Config.Cmd}}",
                &agent,
            ],
            &format!("cannot read the command of {agent}"),
        )?;
        let words: Vec<String> = serde_json::from_str(&words).unwrap_or_default();
        Ok(words.last().is_some_and(|w| w == RELATIVE))
    }

    /// Whether the start script sets worktree.useRelativePaths in the repos (WS-04). Git
    /// before 2.48 on the host refuses what Git in the agent then makes. Its version must
    /// not make the agent new, so it is no part of the settings
    pub fn sets_relative_worktrees(&self) -> bool {
        self.setting("project", "relative_worktrees") == "on"
            && sys::version_ge(&sys::tool_version("git"), "2.48")
    }

    /// How to reach an agent without exec
    fn hint_attach(&mut self) -> Result<()> {
        if !self.isolation(AGENT)?.has_exec() {
            let hint = format!("run '{} attach' to open the terminal of the agent", prog());
            self.ui.print_hint(&hint);
        }
        Ok(())
    }

    /// WS-08: the source of the first mount at the agent's Git config, or at a
    /// folder that holds it
    pub fn git_mount(&self) -> Result<Option<String>> {
        let at = re!(r"^(\.config|(\.gitconfig|\.config/git)(/.*)?)$");
        let m = self.mounts()?;
        let found = m.targets().position(|t| at.is_match(t));
        Ok(found.map(|n| m.binds(&self.mounts_dir())[n].source.clone()))
    }

    /// WS-08, AD-79: after the agent is up, sets its global Git identity for
    /// git_author host or app. A mounted Git config is the user's own file, so it
    /// stays as it is. Only warns, never fails
    fn set_git_identity(&mut self) -> Result<()> {
        let mode = self.setting("agent", "git_author");
        if mode == "none" {
            return Ok(());
        }
        if let Some(m) = self.git_mount()? {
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
        // shell_command has set it
        if !self.isolation(AGENT)?.has_exec() {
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
