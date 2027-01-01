//! update: new versions of sbx-base/ and IMAGES.lock (CM-05, UP, UQ of
//! docs/spec-layout-v2.md)

use crate::app::{App, prog};
use crate::base::{Manifest, Snapshot, fetch};
use crate::checks::edited_fix;
use crate::cli::UpdateArgs;
use crate::container::PROXY;
use crate::error::{Result, fail_hint};
use crate::images::{
    ImageCheck, ImageLock, SERVICES, SharedImage, State, image_repo, image_var, short_digest,
};
use crate::shared::newer_text;
use crate::sys::{self, env, real, within};
use crate::ui::{Kind, outln, wrap};

/// What an update found
#[derive(Default)]
struct Report {
    old: Option<Manifest>,
    /// Base files that differ from the installed MANIFEST
    edited: Vec<String>,
    /// Changed base files with "added", "removed", or nothing, in name order
    changed: Vec<(String, &'static str)>,
    /// The services that the next up recreates
    recreate: Vec<&'static str>,
    new_base: bool,
    new_lock: bool,
    /// The newer image of the shared proxy
    pull: Option<String>,
}

impl Report {
    /// Compares the fetched snapshot with the installed one. A changed file below
    /// images/ is not listed, but the base is not up to date
    fn compare(&mut self, new: &Manifest) {
        let none = Manifest::default();
        let old = self.old.as_ref().unwrap_or(&none);
        let mut changed = Vec::new();
        for (f, hash) in &new.files {
            match old.files.get(f) {
                None => changed.push((f.clone(), "added")),
                Some(h) if h != hash => changed.push((f.clone(), "")),
                _ => {}
            }
        }
        let gone = old.files.keys().filter(|f| !new.files.contains_key(*f));
        changed.extend(gone.map(|f| (f.clone(), "removed")));
        changed.retain(|(f, _)| !f.starts_with("images/"));
        changed.sort();
        self.changed = changed;
    }
}

impl App {
    /// Reads the installed sbx-base/ to compare with; a missing or unreadable one
    /// counts as none. UQ-06: warns about edited, missing, or extra files, which
    /// the swap drops; a shadow made now would record the edited file as its
    /// ancestor
    fn update_old_base(&mut self, r: &mut Report) {
        let Ok(old) = self.read_manifest() else {
            return;
        };
        let (run, base) = (prog(), self.base_dir());
        let mut files: Vec<String> = sys::files_below(&base);
        files.retain(|f| f != "MANIFEST");
        files.extend(old.files.keys().cloned());
        files.sort();
        files.dedup();
        self.ui.warn_hold();
        for f in files {
            let p = format!("{base}/{f}");
            let (msg, hint) = match old.files.get(&f) {
                None => (
                    format!("sbx-base/{f} is not in MANIFEST; update removes it"),
                    format!(
                        "to keep such files, copy them away before the update; '{run} update --dry-run' lists them"
                    ),
                ),
                Some(_) if !sys::is_file(&p) => (
                    format!("sbx-base/{f} is missing; update restores it"),
                    format!(
                        "to change a base file, run '{run} shadow <file>' instead of removing it"
                    ),
                ),
                // a file that cannot be read counts as edited
                Some(h) if sys::sha256(&p).ok().as_ref() != Some(h) => (
                    format!("sbx-base/{f} was edited; update replaces it"),
                    edited_fix(&f),
                ),
                Some(_) => continue,
            };
            self.ui.warn(msg, hint);
            r.edited.push(f);
        }
        self.ui.warn_flush();
        r.old = Some(old);
    }

    /// OUT-10 CM-05: the report of the base: its state, then a line per changed
    /// base file and per stale shadow. The hint of the ! lines is the question
    /// below the report
    fn report_base(&mut self, r: &mut Report, new: &Manifest) {
        let object = "sbx-base/";
        let v = &new.version;
        r.new_base = true;
        match &r.old {
            None => {
                let word = if sys::is_file(format!("{}/MANIFEST", self.base_dir())) {
                    "Unreadable"
                } else {
                    "Missing"
                };
                self.ui
                    .line(Kind::Warn, object, word, &format!("-> {v}"), "");
            }
            // MANIFEST records the source and the ref too, so a new base_ref with the
            // same commit is a change
            Some(old) if old != new => {
                let text = match old.version == *v {
                    true => format!("{v} with another commit, base_repo, or base_ref"),
                    false => format!("{} -> {v}", old.version),
                };
                self.ui.line(Kind::Warn, object, "Outdated", &text, "");
                for (f, how) in &r.changed {
                    self.ui.line(Kind::Warn, f, "Changed", how, "");
                }
            }
            Some(_) if !r.edited.is_empty() => self.ui.line(Kind::Warn, object, "Edited", v, ""),
            Some(_) => {
                r.new_base = false;
                self.ui.ok(object, "Up to date", v);
            }
        }
    }

    /// UQ-09: a line per default image that has no lock, or whose lock has another
    /// version than the fetched base; update --base leaves it so
    fn report_behind(&mut self, new: &str) -> Result<()> {
        let lock = ImageLock::read(&self.root)?;
        for name in SERVICES {
            if name == PROXY && self.is_shared() {
                continue;
            }
            if self.get(name, "image").is_some() || self.unlocked_reason(name).is_some() {
                continue;
            }
            let Ok(want) = self.default_reference(name, new) else {
                continue;
            };
            let version = |r: &str| r.rsplit(':').next().unwrap_or_default().to_string();
            let (word, text) = match lock.records.get(&image_var(name)) {
                None => ("Not locked", format!("the base has {}", version(&want))),
                Some((r, _)) if *r == want => continue,
                Some((r, _)) if image_repo(r) == image_repo(&want) => (
                    "Outdated",
                    format!("locked at {}, the base has {}", version(r), version(&want)),
                ),
                // versions of different images say nothing without their names
                Some((r, _)) => ("Outdated", format!("locked at {r}, the base has {want}")),
            };
            self.ui.line(
                Kind::Warn,
                name,
                word,
                &text,
                &format!("run '{} update --images'", prog()),
            );
        }
        Ok(())
    }

    /// UQ-11, IL-02: an image as "<version> (<date or digest>)" for the default
    /// image, else, as the base has no version for it, "<digest> (<date>)"
    fn image_label(&self, name: &str, reference: &str, pin: &str, date: &str) -> String {
        let default = crate::app::default_image(name);
        let repo = image_repo(&default);
        let digest = short_digest(pin);
        if self.get(name, "image").is_none() && image_repo(reference) == repo {
            let version = reference
                .strip_prefix(repo)
                .and_then(|v| v.strip_prefix(':'))
                .unwrap_or(reference);
            return format!(
                "{version} ({})",
                if date.is_empty() { digest } else { date }
            );
        }
        if date.is_empty() {
            digest.into()
        } else {
            format!("{digest} ({date})")
        }
    }

    /// UQ-08: checks the images against base folder `folder` and prints a line per
    /// image; a failed lookup ends the update before any change
    fn report_images(&mut self, r: &mut Report, folder: &str, base: bool) -> Result<ImageCheck> {
        let run = prog();
        self.ui.working(
            "images",
            "Checking",
            "the registry for new versions and rebuilds",
        );
        let (alt, fix) = if base {
            (
                format!(", or run '{run} update --base', which checks no images"),
                format!(
                    "to update only sbx-base/, run '{run} update --base', which needs no registry"
                ),
            )
        } else {
            (
                String::new(),
                format!(
                    "check the network and the login of the registry, then run '{run} update --images' again"
                ),
            )
        };
        self.check_mode()?;
        let mut check = self.check_images(folder, &alt)?;
        let mut shared = None;
        if self.is_shared() && check.error.is_none() {
            shared = Some(self.check_shared_image(&alt, None)?);
        }
        if let Some(SharedImage::Failed(e)) = &shared {
            check.error = Some(e.clone());
        }
        if let Some(e) = &check.error {
            return Err(fail_hint(
                format!("cannot check the images: {e}; nothing was changed"),
                fix,
            ));
        }
        check.load_dates()?;
        for c in &check.images {
            let old = check.lock.records.get(&image_var(c.name));
            if c.state == State::Skipped {
                // a record that is no longer used would make up warn (UP-A3)
                if old.is_none() || check.kept(c.name).is_some() {
                    self.ui.line(Kind::Skip, c.name, "Skipped", &c.why, "");
                    continue;
                }
                let text = format!("{}; its lock is removed", c.why);
                self.ui.line(Kind::Warn, c.name, "Skipped", &text, "");
            } else {
                let mut new = self.image_label(c.name, &c.reference, &c.pin, &c.new_date);
                if c.state == State::UpToDate {
                    // the version is enough, as the digest is the locked one
                    let v = new.split(" (").next().unwrap_or_default().to_string();
                    self.ui.ok(c.name, "Up to date", &v);
                    continue;
                }
                if let Some((reference, pin)) = old {
                    let mut before = self.image_label(c.name, reference, pin, &c.old_date);
                    if before == new {
                        // two builds of one day differ only in their digests
                        before = self.image_label(c.name, reference, pin, "");
                        new = self.image_label(c.name, &c.reference, &c.pin, "");
                    }
                    new = format!("{before} -> {new}");
                }
                let word = if c.state == State::Unlocked {
                    "Not locked"
                } else {
                    c.state.text()
                };
                self.ui.line(Kind::Warn, c.name, word, &new, "");
            }
            r.new_lock = true;
            // another image recreates the service (UQ-05)
            r.recreate.push(c.name);
        }
        let all = "shared by all projects";
        match shared {
            Some(SharedImage::UpToDate) => self.ui.ok(PROXY, "Up to date", all),
            Some(SharedImage::Skipped(why)) => {
                self.ui
                    .line(Kind::Skip, PROXY, "Skipped", &format!("{why}; {all}"), "");
            }
            Some(SharedImage::Newer(image, date)) => {
                let text = format!("{}; {all}", newer_text(&image, &date));
                self.ui.line(Kind::Warn, PROXY, "Outdated", &text, "");
                r.pull = Some(image);
            }
            Some(SharedImage::Failed(_)) | None => {}
        }
        if !check.lock.bad.is_empty() {
            r.new_lock = true;
            self.ui.line(
                Kind::Warn,
                "IMAGES.lock",
                "Malformed",
                "its unusable lines are dropped",
                "",
            );
        }
        Ok(check)
    }

    /// UQ-05, BI-02: true when the agent is built from a folder of sbx-base/ and
    /// the fetched base gives its image another tag, which the next up builds. With
    /// the same tag, up keeps the image that exists
    fn agent_tag_changes(&self, new: &str) -> bool {
        if env("SBX_AGENT_IMAGE").is_some() || self.get("agent", "image").is_some() {
            return false;
        }
        let Some(b) = self.get("agent", "build") else {
            return false;
        };
        let (b, base) = (real(&self.build_path(&b)), real(&self.base_dir()));
        let version =
            |dir: &str| crate::images::build_version(&format!("{dir}{}", &b[base.len()..]));
        within(&b, &base) && version(&self.base_dir()) != version(new)
    }

    /// UQ-05: the text below the report: the services that the next up recreates,
    /// and the loss of files in the agent when it can be one of them
    fn report_effect(&mut self, r: &Report, new: Option<&str>) {
        let run = prog();
        let mut text = Vec::new();
        if !r.recreate.is_empty() {
            text.push(format!(
                "The next '{run} up' downloads missing images and recreates: {}",
                r.recreate.join(", ")
            ));
        }
        if r.pull.is_some() {
            text.push(format!(
                "The next '{run} up' makes the shared proxy new; while agents of other projects run, it asks first"
            ));
        }
        let agent = r.recreate.contains(&"agent")
            || r.new_base && new.is_some_and(|n| self.agent_tag_changes(n));
        if agent {
            text.push(format!("With the next '{run} up', the agent may be recreated; its files outside the mounts are lost"));
        }
        if text.is_empty() {
            return;
        }
        outln("");
        for t in text {
            let t = format!("{}{t}", self.ui.dry);
            let t = if self.ui.tty() {
                wrap(&t, self.ui.columns(), 0, false)
            } else {
                t
            };
            outln(&t);
        }
    }

    /// LF-03: applies the report: the base first, then the lock, with a status line
    /// for each, so that a failure of the second shows what was done
    fn update_apply(
        &mut self,
        r: &Report,
        new: Option<Snapshot>,
        images: Option<ImageCheck>,
    ) -> Result<()> {
        let mut done = "";
        if let Some(s) = new.filter(|_| r.new_base) {
            let m = s.install(&self.root)?;
            match &r.old {
                None => self.ui.ok("sbx-base/", "Fetched", &m.version),
                Some(o) if o.version == m.version => self.ui.ok("sbx-base/", "Updated", &m.version),
                Some(o) => {
                    let text = format!("{} -> {}", o.version, m.version);
                    self.ui.ok("sbx-base/", "Updated", &text);
                }
            }
            done = "sbx-base/ is updated";
        }
        if let Some(c) = images.filter(|_| r.new_lock) {
            c.write_lock(&self.root, done)?;
            self.ui.ok("IMAGES.lock", "Written", "");
        }
        if let Some(image) = &r.pull {
            self.pull_image(image)?;
            self.ui.ok(PROXY, "Pulled", image);
        }
        Ok(())
    }

    /// CM-05, UQ: checks sbx-base/ and IMAGES.lock, reports all changes, asks once,
    /// and applies them. Nothing in the project changes before the answer
    pub fn update(&mut self, a: &UpdateArgs) -> Result<()> {
        // UQ-04: both options are the same as neither
        let (base, images) = (a.base || !a.images, a.images || !a.base);
        if a.dry_run {
            // OUT-10 CM-05: every line of a dry run starts with the prefix
            self.ui.dry = "DRY-RUN MODE - ";
        }
        self.load_config()?;
        self.enter_project()?;
        let source = if base {
            Some(self.base_source()?)
        } else {
            None
        };
        // CMD-33, UQ-07: no lifecycle command may run until the changes are done;
        // --dry-run writes nothing
        if !a.dry_run {
            self.acquire_lock()?;
        }
        if images {
            self.ui.columns_for(
                &["images", "agent", "proxy", "IMAGES.lock"],
                &["Checking", "Not locked", "Up to date"],
            );
        }
        self.ui.hold();
        let mut r = Report::default();
        let mut new = None;
        if let Some(src) = source {
            self.update_old_base(&mut r);
            // OUT-03: the fetch is a slow step; the report prints its status line
            self.ui.working(
                "sbx-base/",
                "Fetching",
                &format!("{} at {}", src.url, src.reference),
            );
            let s = fetch(&self.root, &src)?;
            r.compare(&s.manifest);
            new = Some(s);
        }
        let folder = new.as_ref().map_or(self.base_dir(), Snapshot::dir);
        let mut stale = Vec::new();
        if base {
            stale = self.stale_shadows(&self.read_shadows()?, &folder)?;
        }
        if let Some(s) = &new {
            self.report_base(&mut r, &s.manifest);
        }
        for n in &stale {
            self.stale_line(n);
        }
        let mut check = None;
        if images {
            check = Some(self.report_images(&mut r, &folder, base)?);
        } else {
            self.report_behind(&folder)?;
        }
        self.ui.end();
        if r.new_base || r.new_lock || r.pull.is_some() {
            self.report_effect(&r, new.is_some().then_some(folder.as_str()));
            if a.dry_run {
                return Ok(());
            }
            if !a.yes && !sys::stdin_is_tty() {
                // UQ-03: the scope of this run as options
                let mut opts = String::new();
                for (given, opt) in [(!images, " --base"), (!base, " --images")] {
                    opts += if given { opt } else { "" };
                }
                return Err(fail_hint(
                    "no terminal for the question; nothing was changed",
                    format!("run '{} update{opts} --yes' to apply the changes", prog()),
                ));
            }
            // UQ-01: also an empty answer and the end of input change nothing
            if !a.yes && !self.ui.confirm("Apply? [y/N] ")? {
                return Ok(());
            }
        }
        if a.dry_run {
            return Ok(());
        }
        self.update_apply(&r, new, check)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn manifest(files: &[(&str, &str)]) -> Manifest {
        let files = files
            .iter()
            .map(|(f, h)| (f.to_string(), h.to_string()))
            .collect();
        Manifest {
            version: "v1".into(),
            files,
            ..Manifest::default()
        }
    }

    #[test]
    fn a_comparison_lists_base_files_only() {
        let old = manifest(&[
            ("a", "1"),
            ("b", "1"),
            ("c", "1"),
            ("images/x/VERSION", "1"),
        ]);
        let mut r = Report {
            old: Some(old.clone()),
            ..Report::default()
        };
        r.compare(&old);
        assert!(r.changed.is_empty());
        r.compare(&manifest(&[
            ("a", "1"),
            ("b", "2"),
            ("d", "1"),
            ("images/x/VERSION", "2"),
        ]));
        let list: Vec<_> = r
            .changed
            .iter()
            .map(|(f, how)| (f.as_str(), *how))
            .collect();
        assert_eq!(list, [("b", ""), ("c", "removed"), ("d", "added")]);
    }
}
