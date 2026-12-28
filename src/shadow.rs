//! Shadows of base files (SH, DF of docs/spec-layout-v2.md)

use std::collections::BTreeMap;
use std::fs;
use std::process::{Command, Stdio};

use crate::app::{App, prog};
use crate::base::{Manifest, is_sha256, plain_name};
use crate::cli::ShadowArgs;
use crate::error::{Error, IoContext, Result, fail, fail_hint, usage};
use crate::sys;
use crate::ui::{Kind, Message, outln};

struct Record {
    source: String,
    commit: String,
    hash: String,
}

/// sbx-local/SHADOWS (SH-01)
#[derive(Default)]
pub struct Shadows {
    records: BTreeMap<String, Record>,
    /// Number and text of the lines that are no records
    pub bad: Vec<(usize, String)>,
}

impl Shadows {
    fn parse(text: &str) -> Self {
        let mut s = Shadows::default();
        for (i, line) in text.lines().enumerate() {
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            match line.split('\t').collect::<Vec<_>>()[..] {
                [name, source, commit, hash]
                    if plain_name(name)
                        && !source.is_empty()
                        && !commit.is_empty()
                        && is_sha256(hash) =>
                {
                    let r = Record {
                        source: source.into(),
                        commit: commit.into(),
                        hash: hash.into(),
                    };
                    s.records.insert(name.into(), r);
                }
                _ => s.bad.push((i + 1, line.into())),
            }
        }
        s
    }

    pub fn has(&self, name: &str) -> bool {
        self.records.contains_key(name)
    }

    pub fn names(&self) -> impl Iterator<Item = &String> {
        self.records.keys()
    }

    /// The SHA-256 of the ancestor of shadow `name`
    pub fn hash(&self, name: &str) -> &str {
        self.records.get(name).map_or("", |r| &r.hash)
    }
}

/// The one file operand of shadow and diff (V7-19)
fn one_file(args: &[String]) -> Result<&str> {
    match args {
        [] => Err(usage("file required")),
        [f] => Ok(f),
        [_, extra, ..] => Err(usage(format!("unexpected argument '{extra}'"))),
    }
}

impl App {
    pub fn read_shadows(&self) -> Result<Shadows> {
        let f = format!("{}/SHADOWS", self.local_dir());
        if !sys::is_file(&f) {
            return Ok(Shadows::default());
        }
        Ok(Shadows::parse(&sys::read(&f)?))
    }

    fn write_shadows(&self, s: &Shadows) -> Result<()> {
        sys::mkdir(&self.local_dir())?;
        let mut text = String::from("# sbxctr shadows\n");
        for (n, r) in &s.records {
            text += &format!("{n}\t{}\t{}\t{}\n", r.source, r.commit, r.hash);
        }
        let f = format!("{}/SHADOWS", self.local_dir());
        sys::write_atomic(&f, &text).or_fail(format!("cannot write {f}"))
    }

    /// SH-04: a shadow is stale when its ancestor differs from the base file in
    /// folder `base`, or that file does not exist
    pub fn is_stale(&self, s: &Shadows, name: &str, base: &str) -> Result<bool> {
        let f = format!("{base}/{name}");
        Ok(!sys::is_file(&f) || sys::sha256(&f)? != s.hash(name))
    }

    /// The stale shadows against folder `base`; one without its local file is
    /// ignored (SH-05)
    pub fn stale_shadows(&self, s: &Shadows, base: &str) -> Result<Vec<String>> {
        let mut out = Vec::new();
        for n in s.names() {
            if sys::is_file(format!("{}/{n}", self.local_dir())) && self.is_stale(s, n, base)? {
                out.push(n.clone());
            }
        }
        Ok(out)
    }

    /// The base files that sbx-local/ overrides without a record (SH-06)
    pub fn untracked(&self, s: &Shadows) -> Vec<String> {
        let mut files = self.base_files();
        files.retain(|f| sys::is_file(format!("{}/{f}", self.local_dir())) && !s.has(f));
        files
    }

    pub fn untracked_problem(&self, name: &str) -> Message {
        (
            format!("sbx-local/{name} overrides the base without a SHADOWS record"),
            format!(
                "remove it, or move it away, run '{} shadow {name}', and copy your changes back",
                prog()
            ),
        )
    }

    /// OUT-10 CM-05: the status line of a stale shadow
    pub fn stale_line(&mut self, name: &str) {
        let hint = format!("run '{} diff {name}'", prog());
        self.ui.line(
            Kind::Warn,
            name,
            "Stale",
            "base changed since the shadow",
            &hint,
        );
    }

    fn copy_base(&self, name: &str, to: &str) -> Result<()> {
        let what = format!("cannot write {to}");
        let _ = fs::remove_file(to);
        fs::copy(format!("{}/{name}", self.base_dir()), to).or_fail(&what)?;
        sys::chmod(to, 0o644).or_fail(&what)
    }

    /// Copies the base file to sbx-local/.ancestor/ and writes its record with
    /// the source and commit of MANIFEST; a -dirty version marks the commit
    pub fn set_ancestor(&self, m: &Manifest, s: &mut Shadows, name: &str) -> Result<()> {
        let dir = format!("{}/.ancestor", self.local_dir());
        sys::mkdir(&dir)?;
        let ancestor = format!("{dir}/{name}");
        self.copy_base(name, &ancestor)?;
        let dirty = if m.version.ends_with("-dirty") {
            "-dirty"
        } else {
            ""
        };
        let record = Record {
            source: m.source.clone(),
            commit: format!("{}{dirty}", m.commit),
            hash: sys::sha256(&ancestor)?,
        };
        s.records.insert(name.into(), record);
        self.write_shadows(s)
    }

    /// SH-02: copies a base file to sbx-local/ and records it; a leftover record
    /// or ancestor is replaced
    pub fn make_shadow(&mut self, m: &Manifest, s: &mut Shadows, name: &str) -> Result<()> {
        let local = format!("{}/{name}", self.local_dir());
        if sys::exists(&local) {
            if !s.has(name) {
                let (msg, hint) = self.untracked_problem(name);
                return Err(fail_hint(msg, hint));
            }
            return Err(fail_hint(
                format!("sbx-local/{name} exists"),
                format!(
                    "edit it, or run '{} shadow --ack {name}' after an update",
                    prog()
                ),
            ));
        }
        self.set_ancestor(m, s, name)?;
        self.copy_base(name, &local)?;
        self.ui.ok(name, "Shadowed", &format!("sbx-local/{name}"));
        Ok(())
    }

    pub fn need_base_file(&self, name: &str) -> Result<()> {
        if plain_name(name) && sys::is_file(format!("{}/{name}", self.base_dir())) {
            return Ok(());
        }
        Err(fail_hint(
            format!("'{name}' is not a base file"),
            format!("see 'ls {}'", self.base_dir()),
        ))
    }

    pub fn shadow(&mut self, a: &ShadowArgs) -> Result<()> {
        let f = one_file(&a.args)?;
        self.load_config()?;
        let m = self.load_context()?;
        let mut s = self.read_shadows()?;
        if !a.ack {
            self.need_base_file(f)?;
            self.make_shadow(&m, &mut s, f)?;
            self.ui.cut_hint();
            // OUT-06, OUT-10 SH-02: the next step as a command block
            outln(&format!(
                "\nNext steps:\n  # edit sbx-local/{f}, then:\n  {} up",
                prog()
            ));
            return Ok(());
        }
        if !s.has(f) {
            return Err(fail(format!("{f} is not shadowed")));
        }
        if sys::is_file(format!("{}/{f}", self.base_dir())) {
            self.set_ancestor(&m, &mut s, f)?;
            self.ui.ok(f, "Acknowledged", &m.version);
        } else {
            s.records.remove(f);
            self.write_shadows(&s)?;
            let _ = fs::remove_file(format!("{}/.ancestor/{f}", self.local_dir()));
            let hint = format!("remove sbx-local/{f} if you do not need it");
            self.ui
                .line(Kind::Warn, f, "Extra", "no longer in the base", &hint);
        }
        Ok(())
    }

    /// DF-01 to DF-04: a 3-way merge of the shadow, its ancestor, and the base
    /// file; only local files, so it works offline
    pub fn diff(&mut self, args: &[String]) -> Result<()> {
        let f = one_file(args)?;
        self.load_config()?;
        self.load_context()?;
        let s = self.read_shadows()?;
        let (local, ancestor) = (format!("sbx-local/{f}"), format!("sbx-local/.ancestor/{f}"));
        if !s.has(f) || !sys::is_file(&local) || !sys::is_file(&ancestor) {
            return Err(fail(format!("{f} is not shadowed")));
        }
        if !sys::has("git") {
            return Err(fail("git not found"));
        }
        let base = format!("sbx-base/{f}");
        let mut cmd = Command::new("git");
        cmd.args([
            "merge-file",
            "-p",
            "--diff3",
            "-L",
            &local,
            "-L",
            "ancestor",
            "-L",
            &base,
        ]);
        cmd.args([&local, &ancestor]).stdin(Stdio::null());
        // a removed base file compares as an empty file
        cmd.arg(if sys::is_file(&base) {
            &base
        } else {
            "/dev/null"
        });
        match sys::run(cmd)? {
            0 => Ok(()),
            1..=127 => Err(Error::Exit(1)),
            _ => Err(fail(format!("git merge-file failed for {f}"))),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn records_and_other_lines() {
        let h = "a".repeat(64);
        let s = Shadows::parse(&format!(
            "# c\n\nsquid.conf\tsrc\tc1\t{h}\nx\ty\nMANIFEST\ts\tc\t{h}\n"
        ));
        assert_eq!(s.names().collect::<Vec<_>>(), ["squid.conf"]);
        assert_eq!(s.hash("squid.conf"), h);
        assert_eq!(s.bad.iter().map(|b| b.0).collect::<Vec<_>>(), [4, 5]);
    }
}
