//! The mounts file (WS-06, SH-07): its checks, and config mounts

use std::collections::BTreeMap;

use regex::Captures;

use crate::app::App;
use crate::cli::MountsArgs;
use crate::error::{Error, IoContext, Result, fail_hint};
use crate::sys::{self, re, within};
use crate::ui::Message;

/// The local mounts file that config mounts writes
pub const MOUNTS_YAML: &str = "sbx-local/compose.mounts.yaml";
const MOUNTS_NAME: &str = "compose.mounts.yaml";

struct Entry {
    source: String,
    target: String,
    mode: String,
}

/// The entries of a mounts file (TD-02: only one-line short syntax)
#[derive(Default)]
pub struct Mounts {
    entries: Vec<Entry>,
    /// Targets in lines that are no entries; they count for overlaps only
    loose: Vec<String>,
    /// Number and text of the lines that are not checked
    unchecked: Vec<(usize, String)>,
}

fn is_ignored(line: &str) -> bool {
    re!(r"^\s*((#.*)?|(services|agent|volumes):\s*(\[\])?\s*(#.*)?)$").is_match(line)
}

/// Source, target, and mode of an entry line
fn entry(line: &str) -> Option<Entry> {
    // in an unquoted line, the target would take in a comment and blanks
    let line = match line.contains('"') {
        true => line,
        false => re!(r"\s+#")
            .splitn(line, 2)
            .next()
            .unwrap_or(line)
            .trim_end(),
    };
    let c =
        re!(r#"^\s*-\s+"?\.\./mnt-home/([^":]+):/home/vscode/([^":]+)(:[a-zA-Z,]+)?"?\s*(#.*)?$"#)
            .captures(line)?;
    let mode = c.get(3).map_or("", |m| m.as_str()).trim_start_matches(':');
    Some(Entry {
        source: c[1].into(),
        target: c[2].into(),
        mode: mode.into(),
    })
}

/// A commented line: its indentation and the text of the list item
fn commented(line: &str) -> Option<Captures<'_>> {
    re!(r"^(\s*)#\s*(-\s+.*)$").captures(line)
}

pub fn mount_line(indent: &str, path: &str) -> String {
    format!("{indent}- \"../mnt-home/{path}:/home/vscode/{path}\"")
}

impl Mounts {
    fn parse(text: &str) -> Self {
        let mut m = Mounts::default();
        for (i, line) in text.lines().enumerate() {
            if let Some(e) = entry(line) {
                m.entries.push(e);
            } else if !is_ignored(line) {
                let target = re!(r#"/home/vscode/([^"':,\s]+)"#).captures(line);
                m.loose.extend(target.map(|c| c[1].to_string()));
                m.unchecked.push((i + 1, line.into()));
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

    /// The problems of the entries for mount folder `dir`
    fn problems(&self, dir: &str) -> Vec<Message> {
        let mut out = Vec::new();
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
        unique(
            &mut out,
            "source",
            &self
                .entries
                .iter()
                .map(|e| e.source.as_str())
                .collect::<Vec<_>>(),
        );
        let targets = self.targets().chain(self.loose.iter().map(String::as_str));
        unique(&mut out, "target", &targets.collect::<Vec<_>>());
        out
    }
}

/// Adds a problem and returns false if `path` is not a plain relative path
fn relative(out: &mut Vec<Message>, kind: &str, path: &str) -> bool {
    let bad = path.is_empty()
        || path.starts_with('/')
        || path.split('/').any(|c| c == "..")
        || path.contains('\\');
    if bad {
        out.push((
            format!("invalid {kind} '{path}': must be relative, without '..' components or '\\'"),
            format!("correct the {kind} path of this entry"),
        ));
    }
    !bad
}

/// Short syntax would make the engine create a missing source as a folder; a
/// symlink could point outside mnt-home/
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
            } else if within(a, b) || within(b, a) {
                format!("nested {kind}s '{a}' and '{b}'")
            } else {
                continue;
            };
            out.push((msg, "remove one of them".into()));
        }
    }
}

/// The merge of new mount folders into a mounts file
struct Merge<'a> {
    app: &'a mut App,
    lines: Vec<String>,
    /// Source of a commented entry to its line
    commented: BTreeMap<String, usize>,
}

impl App {
    /// Reads the effective mounts file `file`; with `quiet` without warnings
    /// about lines that are not checked, which Compose still applies
    pub fn read_mounts(&mut self, file: &str, quiet: bool) -> Result<Mounts> {
        let m = Mounts::parse(&sys::read(file)?);
        if quiet {
            return Ok(m);
        }
        self.ui.warn_hold();
        for (n, line) in &m.unchecked {
            let place = format!("{file}:{n}");
            let msg = format!("line not checked: {line}");
            let msg = if self.ui.report {
                msg
            } else {
                format!("{place}: {msg}")
            };
            self.ui.check_warn(
                &place,
                msg,
                "write it as '- \"../mnt-home/<path>:/home/vscode/<path>\"', or check it by hand",
            );
        }
        self.ui.warn_flush();
        Ok(m)
    }

    /// Prints problems as errors and fails if there is one
    pub fn report_problems(&mut self, problems: &[Message]) -> Result<()> {
        if problems.is_empty() {
            return Ok(());
        }
        self.ui.end_before_error();
        self.ui.errors(problems);
        Err(Error::Exit(1))
    }

    /// Step 5 of CM-09: the effective mounts file and mnt-home/; returns the
    /// number of entries
    pub fn check_mounts(&mut self) -> Result<usize> {
        let Some(file) = self.find_effective(MOUNTS_NAME) else {
            let hint = self.update_base();
            self.ui.problem(
                format!("{MOUNTS_NAME} missing in sbx-base/ and sbx-local/"),
                hint,
            )?;
            return Ok(0);
        };
        let m = self.read_mounts(&file, false)?;
        let problems = m.problems(&self.mounts_dir());
        if self.ui.report {
            for (msg, hint) in problems {
                self.ui.problem(msg, hint)?;
            }
        } else {
            self.report_problems(&problems)?;
        }
        self.warn_broker_mounts(&m);
        Ok(m.len())
    }

    /// CMD-20: with the broker on, a mount of the user's gh settings would give
    /// the agent personal credentials that bypass the broker
    fn warn_broker_mounts(&mut self, m: &Mounts) {
        // an invalid value of the key is reported by the setting checks
        if !self.broker_set_on() {
            return;
        }
        for t in m.targets() {
            let t = t.trim_end_matches('/');
            if t == ".config" || within(t, ".config/gh") {
                let text = "can expose personal gh credentials, which bypass the broker";
                let msg = match self.ui.report {
                    true => format!("mount {text}"),
                    false => format!("mount target {t} {text}"),
                };
                self.ui.check_warn(
                    t,
                    msg,
                    "remove this mount; gh in the agent gets its token from the broker",
                );
            }
        }
    }

    /// The top-level entries of mnt-home/ that can be mounted
    fn mount_candidates(&mut self) -> Vec<String> {
        let dir = self.mounts_dir();
        if !sys::is_dir(&dir) {
            self.ui.warn(
                format!("mnt-home/ missing: {dir}"),
                "create it and put your mount sources in it",
            );
            return Vec::new();
        }
        self.ui.warn_hold();
        let mut names = sys::names(&dir);
        names.retain(|n| {
            if n.contains([':', '"', '\\', '\n']) {
                let n = sys::quoted(n);
                self.ui.warn(
                    format!(
                        "skipping mnt-home/{n}: the name contains ':', '\"', '\\', or a newline"
                    ),
                    "rename it to mount it",
                );
                return false;
            }
            // the mark that sys::names leaves for other bytes
            if n.contains(char::REPLACEMENT_CHARACTER) {
                self.ui.warn(
                    format!("skipping mnt-home/{n}: the name is not valid UTF-8"),
                    "rename it to mount it",
                );
                return false;
            }
            if sys::is_link(format!("{dir}/{n}")) {
                self.ui.warn(
                    format!("skipping mnt-home/{n}: symlink"),
                    "replace the symlink with the real file or folder",
                );
                return false;
            }
            true
        });
        self.ui.warn_flush();
        names
    }

    /// The text of `file` with the entries of mnt-home/; `update` disables
    /// entries whose source is gone
    fn merge_mounts(&mut self, file: &str, update: bool) -> Result<String> {
        // the text is written back, so no byte of it may change (AD-92)
        let text = std::fs::read_to_string(file).or_fail(format!("cannot read {file}"))?;
        let dir = self.mounts_dir();
        let mut m = Merge {
            app: self,
            lines: Vec::new(),
            commented: BTreeMap::new(),
        };
        let mut covered: Vec<String> = Vec::new();
        let (mut indent, mut list_indent) = (None::<String>, String::new());
        let (mut anchor, mut volumes) = (None, None);
        for line in text.lines() {
            let at = m.lines.len();
            let mut line = line.to_string();
            let uncommented = commented(&line)
                .and_then(|c| Some((c[1].to_string(), entry(&format!("{}{}", &c[1], &c[2]))?)));
            if let Some(e) = entry(&line) {
                let ind = line[..line.len() - line.trim_start().len()].to_string();
                if update && !sys::resolves(format!("{dir}/{}", e.source)) {
                    line = format!("{ind}# {}", line.trim_start());
                    m.app.ui.ok(&e.source, "Disabled", "");
                    m.commented.insert(e.source, at);
                } else {
                    covered.push(e.source);
                }
                indent.get_or_insert(ind);
                anchor = Some(at);
            } else if let Some((ind, e)) = uncommented {
                indent.get_or_insert(ind);
                m.commented.entry(e.source).or_insert(at);
                anchor = Some(at);
            } else if !is_ignored(&line) {
                let source = re!(r#"\.\./mnt-home/([^"':,\s]+)"#).captures(&line);
                covered.extend(source.map(|c| c[1].to_string()));
            } else if volumes.is_none()
                && let Some(c) = re!(r"^(\s*)volumes:\s*(\[\])?\s*(#.*)?$").captures(&line)
            {
                volumes = Some(at);
                list_indent = format!("{}  ", &c[1]);
                let comment = c
                    .get(3)
                    .map(|m| format!(" {}", m.as_str()))
                    .unwrap_or_default();
                line = format!("{}volumes:{comment}", &c[1]);
            }
            m.lines.push(line);
        }
        let Some(volumes) = volumes else {
            return Err(fail_hint("cannot update: no volumes: list", "use --force"));
        };
        let indent = indent.unwrap_or(list_indent);
        let mut anchor = anchor.unwrap_or(volumes);

        for name in m.app.mount_candidates() {
            if covered.iter().any(|c| within(&name, c) || within(c, &name)) {
                continue;
            }
            if let Some(at) = m.commented.get(&name).copied() {
                m.enable(at, &name);
            } else {
                match m.enable_nested(&name, &dir) {
                    Nested::NoSource => continue,
                    Nested::Enabled => {}
                    Nested::None => {
                        anchor += 1;
                        m.lines.insert(anchor, mount_line(&indent, &name));
                        m.commented
                            .values_mut()
                            .filter(|i| **i >= anchor)
                            .for_each(|i| *i += 1);
                        m.app.ui.ok(&name, "Added", "");
                    }
                }
            }
            covered.push(name);
        }
        Ok(m.lines.join("\n") + "\n")
    }

    /// CF-70 to CF-75, SH-07: writes sbx-local/compose.mounts.yaml, a shadow of
    /// the base file; without a record it is shadowed first
    pub fn config_mounts(&mut self, a: &MountsArgs) -> Result<()> {
        let f = MOUNTS_NAME;
        // the sources are known only after the merge, so tty lines wait
        self.ui.hold();
        // --diff writes nothing, so it prints no Added, Enabled, or Disabled
        self.ui.mute = a.diff;
        self.load_config()?;
        let manifest = self.load_context()?;
        let mut shadows = self.read_shadows()?;
        let (text, current) = if a.force {
            self.need_base_file(f)?;
            (
                self.merge_mounts(&format!("sbx-base/{f}"), false)?,
                self.resolve(f)?,
            )
        } else {
            // no record, or one without its local file: shadow it (again), so the
            // record and the ancestor match the current base file
            if !a.diff && (!shadows.has(f) || !sys::exists(MOUNTS_YAML)) {
                self.need_base_file(f)?;
                self.make_shadow(&manifest, &mut shadows, f)?;
            }
            let file = self.resolve(f)?;
            (self.merge_mounts(&file, true)?, file)
        };
        if a.diff {
            // CF-74, V7-10
            let old = sys::read(&current)?;
            self.show_diff(
                &format!("a/{MOUNTS_YAML}"),
                &format!("b/{MOUNTS_YAML}"),
                &old,
                &text,
            );
            return Ok(());
        }
        if a.force {
            if sys::resolves(MOUNTS_YAML) {
                self.backup(MOUNTS_YAML)?;
            }
            // SH-07, AD-75: the file is made from the current base file, so its
            // record is too, and it is never stale
            self.set_ancestor(&manifest, &mut shadows, f)?;
        }
        sys::write(MOUNTS_YAML, &text)?;
        let m = self.read_mounts(MOUNTS_YAML, false)?;
        let problems = m.problems(&self.mounts_dir());
        self.report_problems(&problems)?;
        self.ui.ok(f, "Written", &format!("{} mounts", m.len()));
        self.ui.end();
        Ok(())
    }
}

enum Nested {
    /// No commented line names a deeper path
    None,
    Enabled,
    NoSource,
}

impl Merge<'_> {
    /// Uncomments the entry line `at` with source `src`
    fn enable(&mut self, at: usize, src: &str) {
        let line = commented(&self.lines[at]).map(|c| format!("{}{}", &c[1], &c[2]));
        if let Some(l) = line {
            self.lines[at] = l;
        }
        self.app.ui.ok(src, "Enabled", "");
    }

    /// Commented lines may list only deeper paths of candidate `name`, e.g.
    /// .config/gh; mounting all of .config would hide the image's files. Enables
    /// those whose source exists
    fn enable_nested(&mut self, name: &str, dir: &str) -> Nested {
        let subs: Vec<(String, usize)> = self
            .commented
            .iter()
            .filter(|(s, _)| s.starts_with(&format!("{name}/")))
            .map(|(s, at)| (s.clone(), *at))
            .collect();
        if subs.is_empty() {
            return Nested::None;
        }
        let mut found = false;
        for (src, at) in &subs {
            if sys::resolves(format!("{dir}/{src}")) {
                self.enable(*at, src);
                found = true;
            }
        }
        if found {
            return Nested::Enabled;
        }
        let list: Vec<&str> = subs.iter().map(|(s, _)| s.as_str()).collect();
        self.app.ui.warn(
            format!(
                "skipping {name}: the base file lists only deeper paths ({})",
                list.join(", ")
            ),
            "create one of them in mnt-home/, or add a line by hand",
        );
        Nested::NoSource
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entries_loose_lines_and_problems() {
        let m = Mounts::parse(
            "services:\n  agent:\n    volumes:\n      - \"../mnt-home/a:/home/vscode/a:ro\" # x\n      \
             - ../mnt-home/b:/home/vscode/b # y\n      # - \"../mnt-home/c:/home/vscode/c\"\n      \
             - type: bind /home/vscode/a/b\n",
        );
        assert_eq!(m.targets().collect::<Vec<_>>(), ["a", "b"]);
        assert_eq!(m.entries[0].mode, "ro");
        assert_eq!(m.unchecked.len(), 1);
        let d = tempfile::tempdir().unwrap();
        std::fs::create_dir(d.path().join("a")).unwrap();
        let texts: Vec<String> = m
            .problems(d.path().to_str().unwrap())
            .into_iter()
            .map(|p| p.0)
            .collect();
        assert_eq!(
            texts,
            ["source missing: mnt-home/b", "nested targets 'a' and 'a/b'"]
        );
    }

    #[test]
    fn paths_must_stay_below_the_mount_folder() {
        let mut out = Vec::new();
        for bad in ["", "/a", "../a", "a/..", "a\\b"] {
            assert!(!relative(&mut out, "source", bad), "{bad}");
        }
        assert!(relative(&mut out, "source", "a..b/c"));
    }
}
