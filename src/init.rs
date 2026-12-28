//! init: creates a project folder (V7-14 of docs/spec-cli.md)

use std::process::Command;

use crate::app::{App, NAME_HINT, prog, suggest_name, valid_name};
use crate::base::{check_source, fetch, git_tail, ref_problem, repo_problem};
use crate::cli::InitArgs;
use crate::config::{Values, find_key, project_template};
use crate::error::{Error, Result, fail, fail_hint, reason, usage, usage_hint};
use crate::images::LOCK_FILE;
use crate::sys::{self, re, real, sh_word};
use crate::ui::{Kind, errln, out};

/// The project that init makes
#[derive(Default)]
struct Plan {
    dir: String,
    name: String,
    /// Empty without --repo, with its folder in mnt-workspaces/
    repo: String,
    repo_dir: String,
    /// Set once the repo folder exists (O72)
    working_dir: String,
    clone_failed: bool,
    fetch_failed: bool,
    failed: bool,
}

/// O71: the last part of a repo URL or path after '/' or ':', without a
/// trailing '/' and '.git', in its original case
fn repo_basename(url: &str) -> &str {
    let s = url.trim_end_matches('/');
    let s = s.strip_suffix(".git").unwrap_or(s).trim_end_matches('/');
    s.rsplit(['/', ':']).next().unwrap_or_default()
}

/// Repo `r` for a command that runs in another folder: a relative local path as
/// an absolute one, a URL (also <host>:<path>) as it is
fn portable_repo(r: &str) -> String {
    if r.starts_with('/') || r.contains("://") || re!("^[^/]+:").is_match(r) {
        return r.into();
    }
    sys::normalize(r)
}

/// O68: Git's last line without its 'fatal: ' or 'error: '
fn git_reason(out: &str) -> String {
    let line = out
        .lines()
        .rev()
        .find(|l| !l.trim().is_empty())
        .unwrap_or("git clone failed");
    let line = line.strip_prefix("fatal: ").unwrap_or(line);
    line.strip_prefix("error: ").unwrap_or(line).to_string()
}

impl Plan {
    /// O71: a name that cannot be a folder in mnt-workspaces/ is a usage error
    /// before any change
    fn set_repo(&mut self, repo: String) -> Result<()> {
        self.repo_dir = repo_basename(&repo).to_string();
        self.repo = repo;
        let d = &self.repo_dir;
        if !re!("^[A-Za-z0-9._][A-Za-z0-9._-]*$").is_match(d)
            || [".", "..", "worktrees"].contains(&d.as_str())
        {
            return Err(usage(format!(
                "--repo: '{d}' cannot be a folder in mnt-workspaces/"
            )));
        }
        Ok(())
    }

    /// RV-15: the name derived from the repo
    fn derive_name(&mut self) -> Result<()> {
        self.name = suggest_name(&self.repo_dir);
        if self.name.is_empty() {
            return Err(usage_hint(
                format!("no name can be derived from '{}'", self.repo),
                "give --name",
            ));
        }
        Ok(())
    }

    /// WS-07: `option` (--here or --dir) set the folder: the hint then has the
    /// rule of a name and a command with a name made from the rejected one
    fn check_name(&self, option: &str) -> Result<()> {
        if valid_name(&self.name) {
            return Ok(());
        }
        let mut hint = NAME_HINT.to_string();
        if !option.is_empty() {
            let n = suggest_name(&self.name);
            let n = if n.is_empty() { "<name>" } else { &n };
            let dir = if option == "--dir" {
                format!(" {}", sh_word(&self.dir))
            } else {
                String::new()
            };
            hint += &format!("; choose a name: {} init {option}{dir} --name {n}", prog());
        }
        Err(fail_hint(
            format!("invalid project name '{}'", self.name),
            hint,
        ))
    }

    /// V7-14: a new project folder must not exist; RV-16: one with
    /// mnt-workspaces/ and no sbxctr.toml is left from an interrupted init, which
    /// --here continues
    fn check_new_dir(&self) -> Result<()> {
        let d = &self.dir;
        if !sys::exists(d) {
            return Ok(());
        }
        let hint = if sys::is_dir(format!("{d}/mnt-workspaces"))
            && !sys::resolves(format!("{d}/sbxctr.toml"))
        {
            format!(
                "to continue, run 'cd {}' and '{} init --here' with your other options",
                sh_word(d),
                prog()
            )
        } else {
            "choose another name with --name, or another folder with --dir".into()
        };
        Err(fail_hint(format!("{d} exists"), hint))
    }

    /// Every check of the folder that can fail, before the first line (V7-14)
    fn check_items(&self) -> Result<()> {
        let d = &self.dir;
        for item in [
            "mnt-home",
            "mnt-workspaces",
            "mnt-workspaces/worktrees",
            "sbx-local",
        ] {
            let p = format!("{d}/{item}");
            if !sys::is_dir(&p) && sys::exists(&p) {
                return Err(fail(format!("{p} exists and is not a folder")));
            }
        }
        if sys::is_dir(format!("{d}/.hidden")) {
            return Err(fail(format!("{d}/.hidden exists and is a folder")));
        }
        // the swap of the fetch would remove an sbx-base/ without MANIFEST
        if sys::exists(format!("{d}/sbx-base")) && !sys::is_file(format!("{d}/sbx-base/MANIFEST")) {
            return Err(fail_hint(
                format!("{d}/sbx-base exists without MANIFEST"),
                "move it away first",
            ));
        }
        Ok(())
    }

    /// V7-14 O70, OUT-06: the one block of next steps; each part only when
    /// needed. T3: commands have no prefix, so they can be pasted; text is a
    /// '# ' comment
    fn next_steps(&self) -> String {
        let run = prog();
        let mut t = String::from("\nNext steps:\n");
        if sys::cwd() != real(&self.dir) {
            t += &format!("  cd {}\n", sh_word(&self.dir));
        }
        // HN-03, HN-05: a failed fetch puts its next step first
        if self.fetch_failed {
            t += &format!("  # fix base_repo or base_ref in sbxctr.toml, then:\n  {run} update\n");
        }
        if self.working_dir.is_empty() {
            let (title, url, dir) = if self.clone_failed {
                let url = sh_word(&portable_repo(&self.repo));
                (
                    "# clone the repo into mnt-workspaces/:",
                    url,
                    self.repo_dir.as_str(),
                )
            } else {
                let title = "# clone your repos into mnt-workspaces/, for example:";
                (title, "<repo-url>".into(), "<repo>")
            };
            t += &format!(
                "  {title}\n  git clone -- {url} mnt-workspaces/{dir}\n  \
                 # optional: set the working directory of the agent container in sbxctr.toml:\n  \
                 #   [agent]\n  #   working_dir = \"/workspaces/{dir}\"\n"
            );
        }
        t + &format!(
            "  # put home mount sources in mnt-home/, then:\n  {run} config mounts\n  {run} up\n"
        )
    }
}

/// A name with the derived one to edit, on a terminal
fn edit_name(prompt: &str, derived: &str) -> Result<String> {
    use rustyline::error::ReadlineError;
    let mut editor =
        rustyline::DefaultEditor::new().map_err(|e| fail(format!("cannot read the name: {e}")))?;
    match editor.readline_with_initial(prompt, (derived, "")) {
        Ok(name) => Ok(name.trim().to_string()),
        Err(ReadlineError::Interrupted) => Err(Error::Exit(130)),
        Err(_) => Ok(String::new()),
    }
}

impl App {
    /// The base of the new project (V7-14): option, then env, then the user file,
    /// then the default. The second value is what init writes uncommented: an
    /// option, or a valid env value other than the default, so later commands use
    /// the same base
    fn init_base(&self, key: &str, option: &Option<String>) -> (String, Option<String>) {
        if let Some(v) = option.as_ref().filter(|v| !v.is_empty()) {
            return (v.clone(), Some(v.clone()));
        }
        let v = self.setting("project", key);
        let k = find_key("project", key);
        let valid = || match key {
            "base_repo" => repo_problem(&v, key).is_none(),
            _ => ref_problem(&v, key).is_none(),
        };
        let write = k.env_value().is_some() && v != k.default_value() && valid();
        (v.clone(), write.then_some(v))
    }

    /// Sets the folder and the name for --here, --dir, or <code_dir>/<name>
    fn init_target(&mut self, a: &InitArgs, p: &mut Plan) -> Result<()> {
        if a.here {
            p.dir = sys::cwd();
            if sys::exists(format!("{}/sbxctr.toml", p.dir)) {
                return Err(fail_hint(
                    format!("{}/sbxctr.toml exists", p.dir),
                    "use another folder; init never overwrites a project",
                ));
            }
        } else if let Some(d) = a.dir.as_ref().filter(|d| !d.is_empty()) {
            // the shell keeps the ~ of --dir=~/x
            p.dir = real(&sys::expand_home(d));
        }
        if !p.dir.is_empty() {
            if p.name.is_empty() {
                p.name = sys::basename(&p.dir).to_string();
            }
            p.check_name(if a.here { "--here" } else { "--dir" })?;
            if a.here {
                return Ok(());
            }
            let parent = sys::parent(&p.dir);
            if !sys::is_dir(&parent) {
                return Err(fail_hint(
                    format!("{parent} missing"),
                    "create the parent folder first",
                ));
            }
            return p.check_new_dir();
        }
        let code_dir = match &a.code_dir {
            Some(d) => real(&sys::expand_home(d)),
            None => sys::clean_slashes(&self.setting("user", "code_dir")),
        };
        if p.name.is_empty() {
            let derived = suggest_name(&p.repo_dir);
            let prompt = format!("Sandbox name [{derived}]: ");
            p.name = match sys::stdin_is_tty() {
                true => edit_name(&prompt, &derived)?,
                false => self.ui.ask(&prompt)?,
            };
            if p.name.is_empty() {
                p.derive_name()?;
            }
        }
        p.check_name("")?;
        // / is the only folder that ends with a slash
        p.dir = format!("{}/{}", code_dir.trim_end_matches('/'), p.name);
        p.check_new_dir()
    }

    /// V7-14 O52: a failed clone, fetch, or check ends with the error status line,
    /// then Git's last lines (O54) and the hint; init goes on and exits 1
    fn init_fail(&mut self, p: &mut Plan, object: &str, why: &str, hint: &str, detail: &str) {
        self.ui.line(Kind::Err, object, "Error", why, "");
        if !detail.is_empty() {
            errln(detail);
        }
        self.ui.print_hint(hint);
        p.failed = true;
    }

    /// Steps 1, 2, and 4 of V7-14: makes one item; a failure stops init, as the
    /// later steps need it
    fn init_item(
        &mut self,
        p: &Plan,
        object: &str,
        make: impl FnOnce() -> std::io::Result<()>,
    ) -> Result<()> {
        if let Err(e) = make() {
            self.ui.line(Kind::Err, object, "Error", &reason(&e), "");
            self.ui.cut_hint();
            self.ui.print_hint(&format!(
                "check that you can write to {}, then run '{} init --here' in it",
                p.dir,
                prog()
            ));
            return Err(Error::Exit(1));
        }
        self.ui.ok(object, "Created", "");
        Ok(())
    }

    /// Step 3, a slow step: clones the repo unless its folder exists. Git's output
    /// is hidden; on a failure its last lines follow the error line (O54)
    fn init_clone(&mut self, p: &mut Plan) -> Result<()> {
        let ws = format!("mnt-workspaces/{}", p.repo_dir);
        if p.repo.is_empty() {
            self.ui.line(Kind::Skip, &ws, "Skipped", "no --repo", "");
            return Ok(());
        }
        let object = format!("{ws}/");
        let target = format!("{}/{ws}", p.dir);
        if sys::is_dir(&target) {
            self.ui.ok(&object, "Exists", "");
        } else {
            self.ui.working(&object, "Cloning", &p.repo);
            let mut c = Command::new("git");
            c.args(["clone", "--", &p.repo, &target]);
            let o = sys::capture(c)?;
            if o.code != 0 {
                let text = format!("{}{}", o.out, o.err);
                let hint = "check the repo and your access to it, then clone it as shown in the next steps";
                p.clone_failed = true;
                self.init_fail(p, &object, &git_reason(&text), hint, &git_tail(&text));
                return Ok(());
            }
            let repo = p.repo.clone();
            self.ui.ok(&object, "Cloned", &repo);
        }
        p.working_dir = format!("/workspaces/{}", p.repo_dir);
        Ok(())
    }

    /// Fetches sbx-base/ (SY-06), a slow step (OUT-03). An invalid value from env
    /// or the user file fails here, as the options were checked before any change
    fn init_fetch(&mut self, p: &mut Plan, repo: &str, reference: &str) -> Result<()> {
        self.ui
            .working("sbx-base/", "Fetching", &format!("{repo} at {reference}"));
        let done = check_source(&p.dir, repo, reference)
            .and_then(|src| fetch(&p.dir, &src))
            .and_then(|snapshot| snapshot.install(&p.dir));
        match done {
            Ok(m) => self.ui.ok("sbx-base/", "Fetched", &m.version),
            Err(Error::Fail { msg, hint, detail }) => {
                let hint = hint.unwrap_or_else(|| self.ui.default_hint());
                p.fetch_failed = true;
                self.init_fail(p, "sbx-base/", &msg, &hint, &detail);
            }
            Err(e) => return Err(e),
        }
        Ok(())
    }

    /// IN-A1: writes sbx-local/IMAGES.lock for the fetched sbx-base/, a slow step
    /// (OUT-03). A wrong setup is a failed step as well (IN-A2): the hint names its
    /// fix, if any, and the command to repeat. A lock that exists stays
    fn init_lock(&mut self, p: &mut Plan) -> Result<()> {
        if sys::resolves(format!("{}/{LOCK_FILE}", p.dir)) {
            self.ui.ok(LOCK_FILE, "Exists", "");
            return Ok(());
        }
        self.ui.working(
            LOCK_FILE,
            "Checking",
            "the registry for the images of sbx-base/",
        );
        let here = sys::cwd();
        self.root = p.dir.clone();
        let done = std::env::set_current_dir(&p.dir)
            .map_err(|_| fail(format!("cannot open {}", p.dir)))
            .and_then(|()| self.check_images(&self.base_dir(), ""))
            .and_then(|c| match &c.error {
                Some(e) => Err(fail(e.clone())),
                None => c.write_lock(""),
            });
        let _ = std::env::set_current_dir(&here);
        match done {
            Ok(()) => self.ui.ok(LOCK_FILE, "Created", ""),
            Err(Error::Fail { msg, hint, .. }) => {
                let mut fix = format!("run '{} update --images'", prog());
                if here != p.dir {
                    fix += &format!(" in {}", p.dir);
                }
                if let Some(h) = hint {
                    fix = format!("{h}, then {fix}");
                }
                self.init_fail(p, LOCK_FILE, &msg, &fix, "");
            }
            Err(e) => return Err(e),
        }
        Ok(())
    }

    pub fn init(&mut self, a: &InitArgs) -> Result<()> {
        let mut p = Plan {
            name: a.name.clone().unwrap_or_default(),
            ..Plan::default()
        };
        // V7-14: the base options are checked as SY-01 and SY-02 before any change
        let problem = a
            .base_repo
            .as_ref()
            .and_then(|v| repo_problem(v, "--base-repo"));
        let problem = problem.or_else(|| {
            a.base_ref
                .as_ref()
                .and_then(|v| ref_problem(v, "--base-ref"))
        });
        if let Some((msg, hint)) = problem {
            return Err(usage_hint(msg, hint));
        }
        let given = a.repo.clone().filter(|r| !r.is_empty());
        match given {
            Some(r) => p.set_repo(r)?,
            None if a.interactive || a.here => {}
            None => return Err(usage("--repo required, not empty")),
        }
        let no_dir = a.dir.as_ref().is_none_or(|d| d.is_empty());
        if !a.interactive && !a.here && p.name.is_empty() && no_dir {
            p.derive_name()?;
        }
        // V7-14: a project file above the current folder is never read, so the base
        // of a new project never comes from another project
        self.project = Some(Values::new());
        self.load_config()?;
        let (base_repo, write_repo) = self.init_base("base_repo", &a.base_repo);
        let (base_ref, write_ref) = self.init_base("base_ref", &a.base_ref);
        if a.interactive && !a.here && p.repo.is_empty() {
            let r = self.ui.ask("Repository (git URL or path): ")?;
            if r.is_empty() {
                return Err(fail("no repository given"));
            }
            p.set_repo(r)?;
        }
        self.init_target(a, &mut p)?;
        p.check_items()?;

        // OUT-01: the objects and status words are known up front
        let clone_object = match p.repo_dir.as_str() {
            "" => "mnt-workspaces/".to_string(),
            d => format!("mnt-workspaces/{d}/"),
        };
        self.ui.columns_for(
            &[
                "mnt-home/",
                "mnt-workspaces/worktrees/",
                "sbx-local/SHADOWS",
                ".hidden",
                "sbxctr.toml",
                LOCK_FILE,
                &clone_object,
                "sbx-base/",
                "git",
            ],
            &[
                "Created", "Exists", "Skipped", "Cloning", "Cloned", "Fetching", "Fetched",
                "Checking", "Outdated", "Error",
            ],
        );
        // OUT-05: the label lines; --interactive adds what it will clone and fetch
        let clone = match p.repo.as_str() {
            "" => "none (no --repo)".to_string(),
            r => format!("{r} into {clone_object}"),
        };
        let base = format!("{base_repo} at {base_ref}");
        let labels = [
            ("Project folder", p.dir.as_str()),
            ("Project name", &p.name),
            ("Clone", &clone),
            ("Base", &base),
        ];
        self.ui
            .labels(if a.interactive { &labels } else { &labels[..2] });
        // AD-69: up sets relative worktrees in the agent, which needs a host Git of
        // 2.48 or later (WS-04); init only warns, with a status line
        let v = if sys::has("git") {
            sys::tool_version("git")
        } else {
            String::new()
        };
        if !v.is_empty() && !sys::version_ge(&v, "2.48") {
            self.ui.line(
                Kind::Warn,
                "git",
                "Outdated",
                &format!("{v} is older than 2.48; 'up' cannot set worktree.useRelativePaths"),
                "install Git 2.48 or later on the host",
            );
        }
        if a.interactive {
            let answer = self.ui.ask("Proceed? [y/N] ")?.to_lowercase();
            if answer != "y" && answer != "yes" {
                return Err(fail("aborted"));
            }
        }

        // steps 1 and 2 of V7-14: one status line per item
        let dir = p.dir.clone();
        for item in ["mnt-home", "mnt-workspaces/worktrees"] {
            let path = format!("{dir}/{item}");
            let object = format!("{item}/");
            if sys::is_dir(&path) {
                self.ui.ok(&object, "Exists", "");
            } else {
                self.init_item(&p, &object, || std::fs::create_dir_all(path))?;
            }
        }
        for (item, text) in [
            ("sbx-local/SHADOWS", "# sbxctr shadows\n"),
            (".hidden", "mnt-home\nsbx-base\nsbx-keep\nsbx-local\n"),
        ] {
            let path = format!("{dir}/{item}");
            if std::path::Path::new(&path).exists() {
                self.ui.ok(item, "Exists", "");
            } else {
                self.init_item(&p, item, || {
                    std::fs::create_dir_all(sys::parent(&path))?;
                    std::fs::write(&path, text)
                })?;
            }
        }
        self.init_clone(&mut p)?;
        // step 4 comes after the clone (O85): an interrupted clone leaves no
        // sbxctr.toml, so init --here can run again
        let mut values = Values::from([("project.name".to_string(), p.name.clone())]);
        let active = [
            ("project.base_repo", write_repo),
            ("project.base_ref", write_ref),
            (
                "project.relative_worktrees",
                a.no_relative_worktrees.then(|| "off".into()),
            ),
            (
                "agent.working_dir",
                Some(p.working_dir.clone()).filter(|d| !d.is_empty()),
            ),
        ];
        values.extend(
            active
                .into_iter()
                .filter_map(|(k, v)| Some((k.to_string(), v?))),
        );
        let text = project_template(&values);
        self.init_item(&p, "sbxctr.toml", || {
            std::fs::write(format!("{dir}/sbxctr.toml"), text)
        })?;
        // step 5: the fetch, or the version of the snapshot that is kept
        self.root = dir.clone();
        if sys::is_file(format!("{dir}/sbx-base/MANIFEST")) {
            let v = self.read_manifest().map(|m| m.version).unwrap_or_default();
            self.ui.ok("sbx-base/", "Exists", &v);
        } else {
            self.init_fetch(&mut p, &base_repo, &base_ref)?;
            // IN-A3: only for a new base, as containers may exist for a kept one
            if !p.fetch_failed {
                self.init_lock(&mut p)?;
            }
        }
        self.ui.cut_hint();
        out(&p.next_steps());
        if p.failed {
            Err(Error::Exit(1))
        } else {
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_repo_gives_the_folder() {
        for (url, want) in [
            ("https://h/o/Repo.git", "Repo"),
            ("git@h:repo", "repo"),
            ("/a/b.git/", "b"),
            ("../x//", "x"),
        ] {
            assert_eq!(repo_basename(url), want, "{url}");
        }
        for bad in ["https://h/worktrees", "..", "/", "a b"] {
            assert!(Plan::default().set_repo(bad.into()).is_err(), "{bad}");
        }
    }

    #[test]
    fn git_errors_lose_their_prefix() {
        assert_eq!(git_reason("a\nfatal: no repo\n\n"), "no repo");
        assert_eq!(git_reason(""), "git clone failed");
        assert_eq!(portable_repo("git@h:x"), "git@h:x");
        assert_eq!(portable_repo("/x/../y"), "/x/../y");
    }
}
