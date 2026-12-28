//! The checks that up and config validate share (CM-09), and config validate

use std::process::{Command, Stdio};

use crate::app::{App, Report, prog};
use crate::base::{Manifest, base_url, ref_problem, repo_problem, writable_problem};
use crate::broker::Preflight;
use crate::cli::{BrokerRun, ScopeArgs};
use crate::config::{self, Scope};
use crate::error::{Error, Result};
use crate::images::Mode;
use crate::sys::{self, re};
use crate::ui::{Kind, Message};

/// O99: how to go on with an edited base file: update alone would drop the edits.
/// A file below images/ is never shadowed, and a copied image folder does not
/// build, so the changes belong into an image of your own
pub fn edited_fix(f: &str) -> String {
    let run = prog();
    match f.starts_with("images/") {
        false => format!(
            "to keep the edits, copy the file away, run '{run} update --base', then '{run} shadow {f}', and reapply them"
        ),
        true => format!(
            "copy the file away, run '{run} update --base', and put the changes into an image of your own (INSTRUCTIONS.md, \"Custom images\")"
        ),
    }
}

impl App {
    /// WS-02: reads [agent] working_dir and its host folder below the root; false
    /// when it is invalid
    pub fn check_working_dir(&mut self) -> Result<bool> {
        let dir = self.setting("agent", "working_dir");
        self.rt.work_rel.clear();
        if !dir.is_empty() {
            if !re!("^/workspaces(/[^/]+)+$").is_match(&dir)
                || dir.split('/').any(|c| c == "." || c == "..")
            {
                self.ui.problem(
                    format!("[agent] working_dir '{dir}' is invalid"),
                    "use /workspaces/<repo>[/<path>]",
                )?;
                self.rt.working_dir = dir;
                return Ok(false);
            }
            self.rt.work_rel = dir.replacen("/workspaces/", "mnt-workspaces/", 1);
        }
        self.rt.working_dir = dir;
        Ok(true)
    }

    /// WS-02: up, start, and validate need the host folder of a set working_dir
    pub fn check_working_dir_host(&mut self) -> Result<()> {
        let rel = &self.rt.work_rel;
        if rel.is_empty() || sys::is_dir(format!("{}/{rel}", self.root)) {
            return Ok(());
        }
        let msg = format!("{rel} missing");
        self.ui.problem(
            msg,
            "clone the repo there, or set [agent] working_dir in sbxctr.toml",
        )
    }

    /// ST-01: the key stale_shadow, refuse or warn
    pub fn stale_mode(&mut self) -> Result<String> {
        let v = self.setting("project", "stale_shadow");
        if v != "refuse" && v != "warn" {
            self.ui.problem(
                format!("stale_shadow '{v}' is invalid"),
                "use refuse or warn",
            )?;
        }
        Ok(v)
    }

    /// WS-04, WS-08: relative_worktrees and git_author
    pub fn check_choices(&mut self) -> Result<()> {
        self.check_relative_worktrees()?;
        let v = self.setting("agent", "git_author");
        if !["none", "host", "app"].contains(&v.as_str()) {
            self.ui.problem(
                format!("[agent] git_author is '{v}'"),
                "use \"none\", \"host\", or \"app\"",
            )?;
        }
        Ok(())
    }

    pub fn check_relative_worktrees(&mut self) -> Result<()> {
        let v = self.setting("project", "relative_worktrees");
        if v != "on" && v != "off" {
            self.ui.problem(
                format!("[project] relative_worktrees is '{v}'"),
                "use \"on\" or \"off\"",
            )?;
        }
        Ok(())
    }

    /// Step 4 of CM-09: the keys of layout v2 and the working_dir folder
    fn check_keys(&mut self) -> Result<()> {
        match self.read_name() {
            Ok(n) => self.name = n,
            Err((msg, hint)) => {
                let subject = std::mem::replace(&mut self.ui.subject, "sbxctr.toml".into());
                self.ui.problem(msg, hint)?;
                self.ui.subject = subject;
                // a valid stand-in keeps the later checks free of follow-up errors
                self.name = "unnamed".into();
            }
        }
        // SY-01, SY-02, AD-75: values the next update would refuse
        let repo = self.setting("project", "base_repo");
        let problems = [
            repo_problem(&repo, "base_repo")
                .or_else(|| writable_problem(&base_url(&repo), &self.root)),
            ref_problem(&self.setting("project", "base_ref"), "base_ref"),
        ];
        for (msg, hint) in problems.into_iter().flatten() {
            self.ui.problem(msg, hint)?;
        }
        if self.check_working_dir()? {
            self.check_working_dir_host()?;
        }
        self.stale_mode()?;
        self.check_choices()?;
        // IM-03, IM-05: the image keys and IMAGES.lock
        self.resolve_images(Mode::Check)
    }

    /// Step 2 of CM-09: SHADOWS against .ancestor/ (validate only), SH-05, and
    /// untracked overrides (SH-06, also up)
    pub fn check_shadow_files(&mut self) -> Result<()> {
        let s = self.read_shadows()?;
        let run = prog();
        if self.ui.report {
            for (n, line) in &s.bad {
                self.ui.problem(
                    format!("sbx-local/SHADOWS:{n}: not a record: {line}"),
                    format!("remove the line, then run '{run} config validate' again"),
                )?;
            }
            for n in s.names() {
                let ancestor = format!("{}/.ancestor/{n}", self.local_dir());
                let ack = format!("run '{run} shadow --ack {n}'");
                if !sys::is_file(&ancestor) {
                    self.ui.problem(
                        format!("SHADOWS lists {n}, but sbx-local/.ancestor/{n} is missing"),
                        ack,
                    )?;
                } else if sys::sha256(&ancestor)? != s.hash(n) {
                    self.ui.problem(
                        format!("sbx-local/.ancestor/{n} does not match its SHADOWS hash"),
                        ack,
                    )?;
                }
                if !sys::is_file(format!("{}/{n}", self.local_dir())) {
                    self.ui.line(
                        Kind::Warn,
                        &format!("sbx-local/{n}"),
                        "Missing",
                        "listed in SHADOWS; the base file applies",
                        &format!("run '{run} shadow {n}' to create it, or remove its line from sbx-local/SHADOWS"),
                    );
                }
            }
        }
        for n in self.untracked(&s) {
            let (msg, hint) = self.untracked_problem(&n);
            self.ui.problem(msg, hint)?;
        }
        Ok(())
    }

    /// Step 3 of CM-09 and ST-02: the stale shadows; `mode` is refuse or warn
    pub fn check_stale(&mut self, mode: &str) -> Result<()> {
        let s = self.read_shadows()?;
        let stale = self.stale_shadows(&s, &self.base_dir())?;
        let run = prog();
        if self.ui.report {
            for n in &stale {
                self.stale_line(n);
            }
            return Ok(());
        }
        if mode == "warn" {
            self.ui.warn_hold();
            for n in &stale {
                self.ui.warn(
                    format!("stale shadow: {n}"),
                    format!("run '{run} diff {n}'"),
                );
            }
            self.ui.warn_flush();
            return Ok(());
        }
        let problems: Vec<Message> = stale
            .iter()
            .map(|n| {
                (
                    format!("stale shadow: {n} (base changed since the shadow)"),
                    format!("run '{run} diff {n}', merge into sbx-local/{n}, then '{run} shadow --ack {n}'; or set [project] stale_shadow = \"warn\""),
                )
            })
            .collect();
        self.report_problems(&problems)
    }

    /// WS-04: the repos mnt-workspaces/<repo> (not worktrees) with .git whose
    /// worktree.useRelativePaths is not true; none unless relative_worktrees is on
    pub fn repos_without_relpaths(&self) -> Result<Vec<String>> {
        let mut out = Vec::new();
        if self.setting("project", "relative_worktrees") != "on" {
            return Ok(out);
        }
        let ws = self.ws_dir();
        for n in sys::names(&ws).into_iter().filter(|n| n != "worktrees") {
            let d = format!("{ws}/{n}");
            if !sys::is_dir(&d) || !std::path::Path::new(&format!("{d}/.git")).exists() {
                continue;
            }
            let mut c = Command::new("git");
            c.args(["-C", &d, "config", "--bool", "worktree.useRelativePaths"])
                .stdin(Stdio::null());
            if sys::capture(c)?.out.trim_end() != "true" {
                out.push(n);
            }
        }
        // hidden folders such as .github come last
        out.sort_by_key(|n| n.starts_with('.'));
        Ok(out)
    }

    /// WS-08: the name and the email for the agent: host takes what git config
    /// --global answers on the host, app takes the keys; a missing value only warns
    pub fn git_identity(&mut self, mode: &str) -> Result<Vec<(&'static str, String)>> {
        let run = prog();
        let mut out = Vec::new();
        self.ui.warn_hold();
        for k in ["name", "email"] {
            let (value, text, fix) = if mode == "host" {
                let mut c = Command::new("git");
                c.args(["config", "--global", &format!("user.{k}")])
                    .stdin(Stdio::null());
                (
                    sys::capture(c)?.out.trim_end_matches('\n').to_string(),
                    format!(
                        "git user.{k} is not set in your global Git config; the agent gets none"
                    ),
                    format!("run 'git config --global user.{k} \"<{k}>\"', then '{run} up' again"),
                )
            } else {
                (
                    self.setting("agent", &format!("git_app_{k}")),
                    format!(
                        "git_author is app, but git_app_{k} is not set; the agent gets no user.{k}"
                    ),
                    format!("set git_app_{k} in [agent], then run '{run} up' again"),
                )
            };
            if value.is_empty() {
                self.ui.check_warn("git identity", text, fix);
            }
            out.push((k, value));
        }
        self.ui.warn_flush();
        Ok(out)
    }

    /// Reports every problem of the settings that up and start check: the proxy,
    /// and with the broker on the broker
    fn check_start_config(&mut self) -> Result<()> {
        let on = self.broker_is_on();
        if let Err((msg, hint)) = &on {
            self.ui.line(Kind::Err, "settings", "Error", msg, hint);
            self.ui.failed = true;
        }
        let on = on.unwrap_or(false);
        let ok = self.check_settings(true, on.then_some(Preflight::Full), &BrokerRun::default())?;
        if !ok {
            self.ui.failed = true;
        } else if on {
            self.ui.ok("broker settings", "OK", "");
        }
        Ok(())
    }

    /// Step 1 of CM-09: MANIFEST against sbx-base/
    fn check_base(&mut self) -> Result<()> {
        let m = match self.read_manifest() {
            Ok(m) => m,
            Err((msg, hint)) => return self.ui.problem(msg, hint),
        };
        let base = self.base_dir();
        for (f, hash) in &m.files {
            let p = format!("{base}/{f}");
            if !sys::is_file(&p) {
                self.ui
                    .problem(format!("sbx-base/{f} missing"), self.update_base())?;
            } else if sys::sha256(&p).ok().as_ref() != Some(hash) {
                self.ui.problem(
                    format!("sbx-base/{f} was edited (hash differs from MANIFEST)"),
                    edited_fix(f),
                )?;
            }
        }
        for f in self.extra_base_files(&m) {
            self.ui.problem(
                format!("sbx-base/{f} is not in MANIFEST"),
                format!("move it away; '{} update' would remove it", prog()),
            )?;
        }
        if let Some((text, hint)) = self.base_version_problem(&m) {
            self.ui
                .line(Kind::Warn, "sbx-base/", "Outdated", &text, &hint);
        }
        Ok(())
    }

    /// The base files and the files below images/ that MANIFEST does not list
    fn extra_base_files(&self, m: &Manifest) -> Vec<String> {
        let mut files = self.base_files();
        let images = sys::files_below(&format!("{}/images", self.base_dir()));
        files.extend(images.into_iter().map(|f| format!("images/{f}")));
        files.retain(|f| !m.files.contains_key(f));
        files
    }

    /// The project part of config validate, steps 1 to 6 of CM-09
    fn validate_project(&mut self) -> Result<()> {
        // the summary of the local files is about them alone
        let file_failed = std::mem::take(&mut self.ui.failed);
        self.ui.subject = "sbx-base/".into();
        self.check_base()?;
        self.ui.subject = "sbx-local/".into();
        self.check_shadow_files()?;
        self.check_stale("warn")?;
        self.ui.subject = "settings".into();
        self.check_keys()?;
        self.ui.subject = "compose.mounts.yaml".into();
        let mounts = self.check_mounts()?;
        // WS-04: validate only warns; up sets the value in the agent
        for r in self.repos_without_relpaths()? {
            self.ui.line(
                Kind::Warn,
                &format!("mnt-workspaces/{r}/"),
                "Missing",
                "worktree.useRelativePaths is not true",
                &format!("run '{} up', which sets it", prog()),
            );
        }
        if !self.ui.failed {
            let shadows = self.read_shadows()?.names().count();
            self.ui.ok(
                "local files",
                "OK",
                &format!("{mounts} mounts, {shadows} shadows"),
            );
        }
        self.ui.failed |= file_failed;
        // step 6: the start check, then the invariants
        self.ui.subject = "settings".into();
        self.check_start_config()?;
        self.ui.subject = "invariants".into();
        self.rt.broker = self.broker_set_on();
        if !sys::has("docker-compose") {
            return self.ui.problem("docker-compose not found", self.tool_fix());
        }
        if let Some(f) = self.missing_compose_file() {
            let msg = format!("{f} missing in sbx-base/ and sbx-local/");
            return self.ui.problem(msg, self.update_base());
        }
        self.compose_env()?;
        match self.check_invariants(true)? {
            Err((msg, hint)) => self.ui.problem(msg, hint)?,
            Ok(broken) => {
                for (msg, hint) in Self::invariant_problems(broken) {
                    self.ui.problem(msg, hint)?;
                }
                // WS-08: warns about missing values of host and app, unless the
                // user's own Git config is mounted
                let mode = self.setting("agent", "git_author");
                if (mode == "host" || mode == "app") && self.rt.git_mount.is_none() {
                    self.git_identity(&mode)?;
                }
            }
        }
        Ok(())
    }

    pub fn config_validate(&mut self, a: &ScopeArgs) -> Result<()> {
        // OUT-08: every check is a status line; the subjects of the error lines are
        // known only when they fail, so tty lines wait for the end
        self.ui.hold();
        self.ui.report = true;
        // HN-02: an invalid value of hints is a warning, also when no hint prints
        self.ui.hints_on();
        let mut files = Vec::new();
        if a.project {
            // only for settings such as the broker; its problems belong to --user
            self.load_file(&config::user_config_path(), Scope::User, Report::Quiet)?;
            self.find_root()?;
        } else {
            files.push((config::user_config_path(), Scope::User));
        }
        if a.project || !a.user && self.find_root_quiet() {
            files.push((self.project_file(), Scope::Project));
        }
        for (f, scope) in files {
            if !sys::is_file(&f) {
                self.ui.line(Kind::Skip, &f, "Skipped", "not found", "");
            } else if self.load_file(&f, scope, Report::Status)? == 0 {
                self.ui.ok(&f, "OK", "");
            } else {
                self.ui.failed = true;
            }
        }
        // without the values of sbxctr.toml the checks would report wrong problems
        if !a.user && !self.root.is_empty() && sys::is_readable(self.project_file()) {
            self.enter_project()?;
            self.need_base()?;
            self.validate_project()?;
        }
        self.ui.end();
        if self.ui.failed {
            Err(Error::Exit(1))
        } else {
            Ok(())
        }
    }
}
