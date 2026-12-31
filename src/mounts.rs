//! The home mounts of the agent (WS-06): [agent] mounts in sbxctr.toml, their
//! checks, and config mounts

use toml_edit::{Array, DocumentMut, Item, Value};

use crate::app::App;
use crate::cli::MountsArgs;
use crate::container::Bind;
use crate::error::{IoContext, Result, fail_hint};
use crate::sys::{self, overlaps, re};
use crate::ui::Message;

pub const AGENT_HOME: &str = "/home/vscode";

/// Folders of mnt-home/ of which config mounts takes only these deeper paths: the
/// whole folder would hide files of the image
const DEEP: [&str; 2] = [".cache/uv", ".config/gh"];

struct Entry {
    /// Relative to mnt-home/
    source: String,
    /// Relative to the agent's home folder
    target: String,
    mode: String,
}

/// The entries of [agent] mounts
#[derive(Default)]
pub struct Mounts {
    entries: Vec<Entry>,
    /// Entries of another form
    bad: Vec<String>,
}

/// The entry "<source>:/home/vscode/<target>[:<mode>]"
fn entry(text: &str) -> Option<Entry> {
    let c = re!("^([^:]+):/home/vscode/([^:]+)(?::([a-zA-Z,]+))?$").captures(text)?;
    Some(Entry {
        source: sys::clean_slashes(&c[1]),
        target: sys::clean_slashes(&c[2]).trim_start_matches('/').into(),
        mode: c.get(3).map_or("", |m| m.as_str()).into(),
    })
}

/// The entry that mounts `path` of mnt-home/ at the same place of the home folder
pub fn mount_entry(path: &str) -> String {
    format!("{path}:{AGENT_HOME}/{path}")
}

impl Mounts {
    pub fn parse<'a>(list: impl IntoIterator<Item = &'a str>) -> Self {
        let mut m = Mounts::default();
        for text in list {
            match entry(text) {
                Some(e) => m.entries.push(e),
                None => m.bad.push(text.into()),
            }
        }
        m
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn targets(&self) -> impl Iterator<Item = &str> {
        self.entries.iter().map(|e| e.target.as_str())
    }

    /// The mounts of the container for mount folder `dir`
    pub fn binds(&self, dir: &str) -> Vec<Bind> {
        let bind = |e: &Entry| Bind {
            source: format!("{dir}/{}", e.source),
            target: format!("{AGENT_HOME}/{}", e.target),
            mode: e.mode.clone(),
        };
        self.entries.iter().map(bind).collect()
    }

    /// The problems of the entries for mount folder `dir`
    fn problems(&self, dir: &str) -> Vec<Message> {
        let mut out = Vec::new();
        for text in &self.bad {
            out.push((
                format!("invalid mount '{text}'"),
                format!("write it as \"<path in mnt-home/>:{AGENT_HOME}/<path>[:<mode>]\""),
            ));
        }
        for e in &self.entries {
            relative(&mut out, "target", &e.target);
            if relative(&mut out, "source", &e.source) {
                out.extend(source_problem(dir, &e.source));
            }
            if !e.mode.is_empty() && !re!("^(ro|rw|z|Z)(,(ro|rw|z|Z))*$").is_match(&e.mode) {
                out.push((
                    format!("invalid mode ':{}' of target '{}'", e.mode, e.target),
                    "use ro, rw, z, or Z, comma-separated".into(),
                ));
            }
        }
        let sources: Vec<&str> = self.entries.iter().map(|e| e.source.as_str()).collect();
        unique(&mut out, "source", &sources);
        unique(&mut out, "target", &self.targets().collect::<Vec<_>>());
        out
    }
}

/// Adds a problem and returns false if `path` is not a plain relative path
fn relative(out: &mut Vec<Message>, kind: &str, path: &str) -> bool {
    let bad = path.is_empty()
        || path.starts_with('/')
        || path.split('/').any(|c| c == "." || c == "..")
        || path.contains('\\')
        || path.chars().any(char::is_control);
    if bad {
        out.push((
            format!(
                "invalid {kind} '{path}': must be relative, without '.' or '..' components or '\\'"
            ),
            format!("correct the {kind} path of this entry"),
        ));
    }
    !bad
}

/// A symlink could point outside mnt-home/
fn source_problem(dir: &str, src: &str) -> Option<Message> {
    let mut path = String::new();
    for part in src.split('/') {
        path = if path.is_empty() {
            part.into()
        } else {
            format!("{path}/{part}")
        };
        if sys::is_link(format!("{dir}/{path}")) {
            return Some((
                format!("source mnt-home/{path} is a symlink"),
                "use the real file or folder".into(),
            ));
        }
    }
    (!sys::exists(format!("{dir}/{src}"))).then(|| {
        (
            format!("source missing: mnt-home/{src}"),
            "create it, or remove the entry".into(),
        )
    })
}

/// Adds a problem for each duplicate or nested pair
fn unique(out: &mut Vec<Message>, kind: &str, paths: &[&str]) {
    for (i, a) in paths.iter().enumerate() {
        for b in &paths[i + 1..] {
            let msg = if a == b {
                format!("duplicate {kind} '{a}'")
            } else if overlaps(a, b) {
                format!("nested {kind}s '{a}' and '{b}'")
            } else {
                continue;
            };
            out.push((msg, "remove one of them".into()));
        }
    }
}

/// The list [agent] mounts of a project file; made when it is missing
fn list(doc: &mut DocumentMut) -> Option<&mut Array> {
    let agent = doc.entry("agent").or_insert(toml_edit::table());
    let item = agent
        .as_table_like_mut()?
        .entry("mounts")
        .or_insert(Item::Value(Value::Array(Array::new())));
    item.as_array_mut()
}

/// Writes each entry of the list on its own line
fn one_per_line(list: &mut Array) {
    for v in list.iter_mut() {
        // a comment above an entry stays
        let above = v.decor().prefix().and_then(|p| p.as_str()).unwrap_or("");
        if !above.contains('\n') {
            v.decor_mut().set_prefix("\n  ");
        }
    }
    list.set_trailing_comma(!list.is_empty());
    let end = list.trailing().as_str().unwrap_or("");
    if !end.contains('\n') {
        list.set_trailing(if list.is_empty() { "" } else { "\n" });
    }
}

impl App {
    /// The mounts that the project file sets
    pub fn mounts(&self) -> Result<Mounts> {
        let text = self.setting("agent", "mounts");
        Ok(Mounts::parse(text.lines()))
    }

    /// Step 5 of CM-09: the mounts and mnt-home/; returns the number of entries
    pub fn check_mounts(&mut self) -> Result<usize> {
        // config validate has a line for it already
        if !self.ui.report && self.broken.iter().any(|(_, b)| b == "agent.mounts") {
            self.ui.problem(
                format!(
                    "mounts in [agent] of {} is not a valid list",
                    self.project_file()
                ),
                "correct it as the warning says; without it, the agent would lose its mounts",
            )?;
        }
        let m = self.mounts()?;
        let problems = m.problems(&self.mounts_dir());
        self.ui.problems(&problems)?;
        Ok(m.len())
    }

    /// The entries of mnt-home/ that can be mounted and that no source in `covered`
    /// overlaps
    fn mount_candidates(&mut self, covered: &[String]) -> Vec<String> {
        let dir = self.mounts_dir();
        if !sys::is_dir(&dir) {
            self.ui.warn(
                format!("mnt-home/ missing: {dir}"),
                "create it and put your mount sources in it",
            );
            return Vec::new();
        }
        self.ui.warn_hold();
        let mut out = Vec::new();
        for n in sys::names(&dir) {
            if covered.iter().any(|c| overlaps(&n, c)) {
                continue;
            }
            // the mark that sys::names leaves for other bytes
            let problem = if n.contains(char::REPLACEMENT_CHARACTER) {
                Some((
                    n.clone(),
                    "the name is not valid UTF-8",
                    "rename it to mount it",
                ))
            } else if n.contains([':', '\\']) || n.chars().any(char::is_control) {
                let why = "the name contains ':', '\\', or a control character";
                Some((sys::quoted(&n), why, "rename it to mount it"))
            } else if sys::is_link(format!("{dir}/{n}")) {
                let fix = "replace the symlink with the real file or folder";
                Some((n.clone(), "symlink", fix))
            } else {
                None
            };
            if let Some((shown, why, fix)) = problem {
                self.ui
                    .warn(format!("skipping mnt-home/{shown}: {why}"), fix);
                continue;
            }
            let deep: Vec<&str> = DEEP
                .into_iter()
                .filter(|d| d.split('/').next() == Some(n.as_str()))
                .collect();
            if deep.is_empty() {
                out.push(n);
                continue;
            }
            let there = |d: &&str| sys::resolves(format!("{dir}/{d}"));
            let found: Vec<String> = deep.iter().copied().filter(there).map(Into::into).collect();
            if found.is_empty() {
                self.ui.warn(
                    format!("skipping {n}: mounting all of it would hide files of the image"),
                    format!(
                        "create {} in mnt-home/, or add a deeper path by hand",
                        deep.join(" or ")
                    ),
                );
            }
            out.extend(found);
        }
        self.ui.warn_flush();
        out
    }

    /// The project file `text` with the entries of mnt-home/ in [agent] mounts:
    /// entries whose source is gone are removed; `force` starts with an empty list
    fn merge_mounts(&mut self, text: &str, force: bool) -> Result<String> {
        let file = self.project_file();
        let mut doc: DocumentMut = text.parse().map_err(|e: toml_edit::TomlError| {
            fail_hint(
                format!("cannot change {file}: {}", e.message()),
                "run 'config validate', and correct the file",
            )
        })?;
        let dir = self.mounts_dir();
        let Some(list) = list(&mut doc) else {
            return Err(fail_hint(
                format!("cannot change {file}: mounts in [agent] is not a list"),
                "write it as mounts = [\"<source>:<target>\"]",
            ));
        };
        if force {
            list.clear();
        }
        let mut covered = Vec::new();
        list.retain(|v| {
            let Some(e) = v.as_str().and_then(entry) else {
                return true;
            };
            let there = sys::resolves(format!("{dir}/{}", e.source));
            if there {
                covered.push(e.source);
            } else {
                self.ui.ok(&e.source, "Removed", "");
            }
            there
        });
        for name in self.mount_candidates(&covered) {
            list.push(mount_entry(&name));
            self.ui.ok(&name, "Added", "");
        }
        one_per_line(list);
        Ok(doc.to_string())
    }

    /// CF-70 to CF-75: merges the folders of mnt-home/ into [agent] mounts
    pub fn config_mounts(&mut self, a: &MountsArgs) -> Result<()> {
        // the sources are known only after the merge, so tty lines wait
        self.ui.hold();
        // --diff writes nothing, so it prints no Added or Removed
        self.ui.mute = a.diff;
        self.load_config()?;
        self.enter_project()?;
        let file = self.project_file();
        // the text is written back, so no byte of it may change (AD-92)
        let old = std::fs::read_to_string(&file).or_fail(format!("cannot read {file}"))?;
        let new = self.merge_mounts(&old, a.force)?;
        if a.diff {
            // CF-74, V7-10
            self.show_diff("a/sbxctr.toml", "b/sbxctr.toml", &old, &new);
            return Ok(());
        }
        if new != old {
            if a.force {
                self.backup(&file)?;
            }
            sys::write_atomic(&file, &new).or_fail(format!("cannot write {file}"))?;
        }
        self.load_file(
            &file,
            crate::config::Scope::Project,
            crate::app::Report::Quiet,
        )?;
        let n = self.check_mounts()?;
        self.ui.ok("sbxctr.toml", "Written", &format!("{n} mounts"));
        self.ui.end();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entries_and_problems() {
        let d = tempfile::tempdir().unwrap();
        let dir = d.path().to_str().unwrap();
        std::fs::create_dir(d.path().join("a")).unwrap();
        let texts = |list: &[&str]| -> Vec<String> {
            let m = Mounts::parse(list.iter().copied());
            m.problems(dir).into_iter().map(|p| p.0).collect()
        };
        assert!(texts(&["a:/home/vscode/a:ro",]).is_empty());
        assert_eq!(
            texts(&["a:/home/vscode/a", "b:/home/vscode/a/b"]),
            ["source missing: mnt-home/b", "nested targets 'a' and 'a/b'"]
        );
        for bad in [
            "a",
            "a:/etc/x",
            "a:b",
            "a:/home/vscode/",
            "a:/home/vscode/a:ro:x",
        ] {
            assert_eq!(texts(&[bad]), [format!("invalid mount '{bad}'")]);
        }
        assert_eq!(
            texts(&["a:/home/vscode/a:rx"]),
            ["invalid mode ':rx' of target 'a'"]
        );
        let binds = Mounts::parse(["a/:/home/vscode//b/:ro"]).binds("/p/mnt-home");
        assert_eq!(binds[0].source, "/p/mnt-home/a");
        assert_eq!(binds[0].target, "/home/vscode/b");
        assert_eq!(binds[0].mode, "ro");
    }

    #[test]
    fn paths_must_stay_below_the_mount_folder() {
        let mut out = Vec::new();
        for bad in ["", "/a", "../a", "a/..", "a/./b", "a\\b", "a\nb"] {
            assert!(!relative(&mut out, "source", bad), "{bad}");
        }
        assert!(relative(&mut out, "source", "a..b/c"));
    }

    #[test]
    fn the_list_is_made_and_keeps_comments() {
        let mut doc: DocumentMut = "[project]\nname = \"x\" # mine\n".parse().unwrap();
        list(&mut doc).unwrap().push("a:/home/vscode/a");
        one_per_line(list(&mut doc).unwrap());
        let want =
            "[project]\nname = \"x\" # mine\n\n[agent]\nmounts = [\n  \"a:/home/vscode/a\",\n]\n";
        assert_eq!(doc.to_string(), want);
        let text = "[agent]\nmounts = [\n  # why\n  \"a:/home/vscode/a\",\n]\n";
        let mut doc: DocumentMut = text.parse().unwrap();
        list(&mut doc).unwrap().push("b:/home/vscode/b");
        one_per_line(list(&mut doc).unwrap());
        let want =
            "[agent]\nmounts = [\n  # why\n  \"a:/home/vscode/a\",\n  \"b:/home/vscode/b\",\n]\n";
        assert_eq!(doc.to_string(), want);
        for (text, want) in [
            ("agent.image = \"i\"\n", "agent.mounts = [\"a\"]\n"),
            ("agent = { image = \"i\" }\n", ", mounts = [\"a\"] }\n"),
        ] {
            let mut doc: DocumentMut = text.parse().unwrap();
            list(&mut doc).unwrap().push("a");
            assert!(doc.to_string().ends_with(want), "{doc}");
        }
        let mut doc: DocumentMut = "[agent]\nmounts = \"a\"\n".parse().unwrap();
        assert!(list(&mut doc).is_none());
    }
}
