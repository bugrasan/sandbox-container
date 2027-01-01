//! config show, path, keys, and gen; diffs and backups

use similar::TextDiff;

use crate::app::{App, Report, file_value, prog, suggest_name};
use crate::cli::{GenArgs, ScopeArgs};
use crate::config::{self, KEYS, Scope, Values};
use crate::error::{IoContext, Result, fail_hint, usage};
use crate::sys;
use crate::ui::{out, outln, wrap};

impl App {
    /// CF-08, CF-09: prints a unified diff, in color on a terminal
    pub fn show_diff(&mut self, old_name: &str, new_name: &str, old: &str, new: &str) {
        let text = TextDiff::from_lines(old, new)
            .unified_diff()
            .header(old_name, new_name)
            .to_string();
        if !self.ui.color() {
            return out(&text);
        }
        for (i, line) in text.lines().enumerate() {
            let sgr = match line.chars().next() {
                _ if i < 2 => "1",
                Some('@') => "36",
                Some('-') => "31",
                Some('+') => "32",
                _ => {
                    outln(line);
                    continue;
                }
            };
            outln(&format!("\x1b[{sgr}m{line}\x1b[0m"));
        }
    }

    /// Copies `file` to <file>.bak-<time>, with a number when that exists
    pub fn backup(&mut self, file: &str) -> Result<()> {
        let bak = sys::free_path(format!("{file}.bak-{}", sys::utc_stamp()));
        std::fs::copy(file, &bak).or_fail(format!("cannot write {bak}"))?;
        self.ui.ok(&bak, "Saved", &format!("backup of {file}"));
        Ok(())
    }

    pub fn config_path(&mut self, a: &ScopeArgs) -> Result<()> {
        let user = config::user_config_path();
        if a.user || a.project {
            let mut path = user;
            if a.project {
                self.find_root()?;
                path = self.project_file();
            }
            let w = self.ui.columns();
            let cell = self.ui.cell(&path, w);
            outln(&cell);
            return Ok(());
        }
        let project = if self.find_root_quiet() {
            self.project_file()
        } else {
            "(none)".into()
        };
        self.ui.show(9, "user:", &user, "");
        self.ui.show(9, "project:", &project, "");
        Ok(())
    }

    /// CM-08: one line per base file with the file that applies and its state,
    /// then the base version; reads only, so a broken snapshot shows less
    fn show_base_files(&mut self) -> Result<()> {
        let s = self.read_shadows()?;
        let mut rows = Vec::new();
        for f in self.base_files() {
            let (dir, mark) = if !sys::is_file(format!("{}/{f}", self.local_dir())) {
                ("sbx-base", "")
            } else if !s.has(&f) {
                ("sbx-local", "   [override, untracked]")
            } else if self.is_stale(&s, &f, &self.base_dir())? {
                ("sbx-local", "   [shadow, stale]")
            } else {
                ("sbx-local", "   [shadow]")
            };
            rows.push((format!("{f}:"), format!("{dir}/{f}"), mark));
        }
        let mut w = rows
            .iter()
            .map(|r| r.0.chars().count() + 1)
            .max()
            .unwrap_or(0)
            .max(13);
        if let Ok(m) = self.read_manifest() {
            let commit = m.commit.get(..7).unwrap_or(&m.commit);
            rows.push((
                "base:".into(),
                format!("{} ({}, {commit})", m.version, m.source),
                "",
            ));
        }
        // OUT-12: a long file name leaves 40 columns for its value and mark
        if self.ui.tty() {
            w = w.min(self.ui.columns().saturating_sub(40));
        }
        for (label, value, mark) in rows {
            self.ui.show(w, &label, &value, mark);
        }
        Ok(())
    }

    pub fn config_show(&mut self, a: &ScopeArgs) -> Result<()> {
        let user = config::user_config_path();
        if a.user {
            self.load_file(&user, Scope::User, Report::Warn)?;
        } else if a.project {
            self.load_project_config()?;
        } else {
            self.load_config()?;
        }
        if !a.project {
            let mark = if sys::is_file(&user) {
                ""
            } else {
                "   [missing]"
            };
            self.ui.show(13, "user:", &user, mark);
        }
        if !a.user {
            if self.find_root_quiet() {
                let f = self.project_file();
                self.ui.show(13, "project:", &f, "");
                self.show_base_files()?;
            } else {
                self.ui.show(13, "project:", "(none)", "");
            }
        }
        // one row per key and section, named <section>.<key> (V7-21)
        let mut rows = vec![("KEY".to_string(), "VALUE".to_string(), "SCOPE")];
        for k in KEYS {
            let id = format!("{}.{}", k.section, k.name);
            let origin = self.origin(k.section, k.name);
            let (value, origin) = if a.user {
                (file_value(&self.user, &id), "user")
            } else if a.project {
                (file_value(&self.project, &id), "project")
            } else {
                (Some(self.setting(k.section, k.name)), origin)
            };
            let Some(value) = value else { continue };
            // a project with its own proxy has its own credentials (AD-103)
            let own = !a.user && !a.project && self.own_credentials();
            let (value, origin) = match id.as_str() {
                "proxy.credentials.folder" if own && !["env", "project"].contains(&origin) => {
                    (self.credential_place().enabled, "default")
                }
                "proxy.credentials.age_file" if own && !["env", "project"].contains(&origin) => {
                    (self.credential_place().age_file, "default")
                }
                _ => (value, origin),
            };
            // a list has one item per line
            let value = value.replace('\n', ", ");
            rows.push((
                id,
                if value.is_empty() && k.name == "allowed_hosts" && origin == "default" {
                    k.default_text()
                } else if value.is_empty() && k.is_list() && origin != "default" {
                    "[]".into()
                } else if value.is_empty() {
                    "\"\"".into()
                } else {
                    value
                },
                origin,
            ));
        }
        let len = |s: &str| s.chars().count();
        let w1 = rows.iter().map(|r| len(&r.0) + 2).max().unwrap_or(0);
        let mut w2 = rows.iter().map(|r| len(&r.1) + 2).max().unwrap_or(0);
        let w3 = rows.iter().map(|r| len(r.2)).max().unwrap_or(0);
        // OUT-12: VALUE shrinks until KEY and SCOPE fit
        if self.ui.tty() {
            w2 = w2.min(self.ui.columns().saturating_sub(w1 + w3));
        }
        outln("");
        for (key, value, origin) in rows {
            let value = self.ui.cell(&value, w2.saturating_sub(2));
            outln(&format!("{key:<w1$}{value:<w2$}{origin}"));
        }
        Ok(())
    }

    /// One block per key and section (V7-21), with the env name of S13.3
    pub fn config_keys(&mut self) -> Result<()> {
        for (i, k) in KEYS.iter().enumerate() {
            if i > 0 {
                outln("");
            }
            outln(k.name);
            let def = match k.default_text() {
                d if d.is_empty() => "\"\"".into(),
                d => d,
            };
            self.ui
                .show(13, "  env:", &k.env_name().unwrap_or("none".into()), "");
            self.ui.show(13, "  files:", k.files.text(), "");
            self.ui.show(13, "  section:", k.section, "");
            self.ui.show(13, "  default:", &def, "");
            // OUT-12: the explanation wraps under itself
            let help = match self.ui.tty() {
                true => wrap(k.help, self.ui.columns().saturating_sub(2), 2, false),
                false => k.help.to_string(),
            };
            outln(&format!("  {help}"));
        }
        Ok(())
    }

    /// S13.5: the name that config gen --project writes: the current valid one,
    /// else the suggestion of WS-07, which can be empty. A file that is not valid
    /// TOML can hold a name, and another one would leave its containers behind
    fn gen_name(&mut self) -> Result<String> {
        let file = self.project_file();
        if let Some(w) = config::syntax_error(&file, Scope::Project) {
            return Err(fail_hint(format!("{}: {}", w.place, w.text), w.hint));
        }
        self.load_file(&file, Scope::Project, Report::Quiet)?;
        Ok(self
            .read_name()
            .unwrap_or_else(|_| suggest_name(sys::basename(&self.root))))
    }

    pub fn config_gen(&mut self, a: &GenArgs) -> Result<()> {
        if !a.user && !a.project {
            return Err(usage("--user or --project required"));
        }
        let (target, text) = if a.user {
            (config::user_config_path(), config::user_template())
        } else {
            self.find_root()?;
            let name = self.gen_name()?;
            // without a name the key stays commented out
            let mut values = Values::from([("project.name".to_string(), name)]);
            values.retain(|_, v| !v.is_empty());
            (self.project_file(), config::project_template(&values))
        };
        if a.dry_run {
            out(&text);
            return Ok(());
        }
        if a.diff {
            let old = if sys::is_file(&target) {
                sys::read(&target)?
            } else {
                String::new()
            };
            if old == text {
                outln("no differences");
            } else {
                self.show_diff(&target, &format!("{target} (template)"), &old, &text);
            }
            return Ok(());
        }
        // the Saved and Written lines share one set of columns
        self.ui.hold();
        if sys::exists(&target) {
            if !a.force {
                return Err(fail_hint(
                    format!("{target} exists"),
                    "use --force to replace it (a backup is kept)",
                ));
            }
            if sys::resolves(&target) {
                self.backup(&target)?;
            } else {
                std::fs::remove_file(&target).or_fail(format!("cannot remove {target}"))?;
            }
        }
        sys::mkdir(&sys::parent(&target))?;
        sys::write(&target, &text)?;
        self.ui.ok(&target, "Written", "");
        self.ui.end();
        Ok(())
    }
}

/// CMD-10, for the hint of doctor and the other commands; the commit follows as
/// in `docker --version`, but not a version that a test sets
pub fn version_line() -> String {
    let version = &*sys::VERSION;
    let build = option_env!("SBXCTR_BUILD")
        .filter(|_| version == env!("CARGO_PKG_VERSION"))
        .map(|b| format!(", build {b}"))
        .unwrap_or_default();
    format!("{} version {version}{build}", prog())
}
