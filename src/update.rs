//! update: new versions of sbx-base/ and IMAGES.lock (CM-05, UP, UQ of
//! docs/spec-layout-v2.md)

use std::process::Command;

use crate::app::{App, prog};
use crate::base::{Manifest, Snapshot, fetch};
use crate::broker::Preflight;
use crate::checks::edited_fix;
use crate::cli::{BrokerRun, UpdateArgs};
use crate::error::{Error, Result, fail, fail_hint};
use crate::images::{
    ImageCheck, ImageLock, Mode, SERVICES, State, Step, dockerfile_missing, image_repo, image_var,
    short_digest,
};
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
    stale: Vec<String>,
    /// The services that the next up recreates
    recreate: Vec<&'static str>,
    /// The installed base is that of the fetch, file by file
    same: bool,
    new_base: bool,
    new_lock: bool,
}

impl Report {
    /// Compares the fetched snapshot with the installed one. A changed file below
    /// images/ is not listed, but the base is not up to date
    fn compare(&mut self, new: &Manifest) {
        let none = Manifest::default();
        let old = self.old.as_ref().unwrap_or(&none);
        // MANIFEST records the source and the ref too, so a new base_ref with the
        // same commit is a change
        self.same = old == new;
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
    /// CM-05: the checks of up, before any change of update --rebuild; only the
    /// rebuild acts on containers and needs the name (WS-07)
    fn update_rebuild_checks(&mut self, base: bool, images: bool) -> Result<String> {
        self.project_name()?;
        self.check_container_folder()?;
        self.check_working_dir()?;
        self.check_working_dir_host()?;
        self.rt.broker = self.broker_is_on()?;
        // a build folder below sbx-base/ is checked after the fetch, if there is one
        self.resolve_images(if base { Mode::Prefetch } else { Mode::Build })?;
        // IM-05: a malformed lock stops pm up, unless this run repairs it
        if !images && let Some(n) = ImageLock::read()?.bad.first() {
            return Err(fail_hint(
                format!("{}:{n}: malformed record", crate::images::LOCK_FILE),
                format!("run '{} update --images'", prog()),
            ));
        }
        let mode = self.stale_mode()?;
        self.check_relative_worktrees()?;
        // the squid.conf listener of the broker depends on the new base, so only
        // the host part of the preflight
        let broker = self.rt.broker.then_some(Preflight::Host);
        if !self.check_settings(true, broker, &BrokerRun::default())? {
            return Err(Error::Exit(1));
        }
        // BI-03: pm up needs a temp folder for the override, while pm down runs
        // without it; write it once, strict
        self.write_override()?;
        self.rt.override_dir = None;
        Ok(mode)
    }

    /// Before pm down of update --rebuild, sbx-base/ or a build folder below it
    /// must hold a Dockerfile in the fetched snapshot, so that a missing one fails
    /// with no change
    fn check_new_build_folders(&self, new: &str) -> Result<()> {
        let base = real(&self.base_dir());
        for name in SERVICES {
            // the caller's variable ignores build, and the Dockerfile of the broker
            // counts only with it on
            if env(&image_var(name)).is_some() || name == "broker" && !self.broker_set_on() {
                continue;
            }
            let Some(b) = self.get(name, "build") else {
                continue;
            };
            let b = b.trim_end_matches('/');
            let abs = real(&self.build_path(b));
            if b.is_empty() || !within(&abs, &base) {
                continue;
            }
            if !sys::is_file(format!("{new}{}/Dockerfile", &abs[base.len()..])) {
                let (msg, hint) = dockerfile_missing(b, name);
                return Err(fail_hint(msg, hint));
            }
        }
        Ok(())
    }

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
            Some(old) if !r.same => {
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
        let lock = ImageLock::read()?;
        for name in SERVICES {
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

    /// IL-04: whether a service has a container: the broker is locked also while it
    /// is off, but not running
    fn image_runs(&self, name: &str) -> bool {
        name != "broker" || self.broker_set_on()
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
        let check = self.check_images(folder, &alt)?;
        if let Some(e) = &check.error {
            return Err(fail_hint(
                format!("cannot check the images: {e}; nothing was changed"),
                fix,
            ));
        }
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
            if self.image_runs(c.name) {
                r.recreate.push(c.name);
            }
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
    /// and the loss of files in the agent when it can be one of them. A shadowed
    /// compose file hides the one of the base, so its change has no effect
    fn report_effect(&mut self, r: &Report, new: Option<&str>) {
        let run = prog();
        let mut text = Vec::new();
        if !r.recreate.is_empty() {
            text.push(format!(
                "The next '{run} up' downloads missing images and recreates: {}",
                r.recreate.join(", ")
            ));
        }
        let compose = ["compose.yaml", "compose.podman.yaml", "compose.mounts.yaml"];
        let agent = r.recreate.contains(&"agent")
            || r.changed
                .iter()
                .map(|c| &c.0)
                .chain(&r.edited)
                .filter(|f| compose.contains(&f.as_str()))
                .any(|f| !sys::is_file(format!("{}/{f}", self.local_dir())))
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

    /// UP-10: the warning of update --rebuild
    fn rebuild_warning(&mut self) {
        self.ui.warn(
            "rebuilding removes the containers and volumes; uncommitted work in them can be lost",
            format!(
                "to keep the containers, run '{} update' without --rebuild",
                prog()
            ),
        );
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
            c.write_lock(done)?;
            self.ui.ok("IMAGES.lock", "Written", "");
        }
        Ok(())
    }

    /// This program with a command of pm; the option --console goes along
    fn own_command(&self, cmd: &str) -> Result<Command> {
        let exe = std::env::current_exe()
            .map_err(|_| fail("cannot find the program file of this command"))?;
        let mut c = Command::new(exe);
        c.args(["pm", cmd]);
        if let Some(form) = &self.ui.console {
            c.args(["--console", form]);
        }
        Ok(c)
    }

    /// UP-09 with the steps of CM-05 after pm down and the changes: build of the
    /// services with a build key, pull of the others, up; the images of the
    /// installed base and lock (UQ-10)
    fn update_rebuild(&mut self) -> Result<()> {
        self.manifest()?;
        self.rt.broker = self.broker_is_on()?;
        self.resolve_images(Mode::Build)?;
        let (mut pull, mut build) = (vec!["socket"], Vec::new());
        for i in &self.rt.images {
            if i.name == "broker" && !self.rt.broker {
                continue;
            }
            match i.step {
                Step::Build => build.push(i.name),
                // a localhost/ image the caller set exists only here
                Step::Env if i.image.starts_with("localhost/") => {}
                _ => pull.push(i.name),
            }
        }
        self.rt.settings = Default::default();
        self.export_compose_env(true)?;
        for (verb, services) in [("build", build), ("pull", pull)] {
            let mut c = self.compose([verb]);
            c.args(&services);
            if !services.is_empty() && sys::run(c)? != 0 {
                return Err(Error::Exit(1));
            }
        }
        // the images that were built and pulled are those that up starts
        let mut up = self.own_command("up")?;
        self.with_env(&mut up);
        sys::must(up)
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
        let mut rebuild = a.rebuild;
        let mode = if rebuild {
            self.update_rebuild_checks(base, images)?
        } else {
            String::new()
        };
        // CMD-33, UQ-07: no lifecycle command may run until the changes are done;
        // --dry-run writes nothing
        if !a.dry_run {
            self.acquire_lock()?;
        }
        if images {
            self.ui.columns_for(
                &["images", "agent", "proxy", "broker", "IMAGES.lock"],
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
        let folder = new
            .as_ref()
            .map_or(self.base_dir(), |s| s.dir.to_string_lossy().into_owned());
        if base || rebuild {
            r.stale = self.stale_shadows(&self.read_shadows()?, &folder)?;
        }
        // ST-02: pm up would refuse the stale shadows after pm down has removed the
        // containers, so this updates without a rebuild
        let refused = rebuild && !r.stale.is_empty() && mode == "refuse";
        rebuild &= !refused;
        if let Some(s) = &new {
            if rebuild {
                self.check_new_build_folders(&folder)?;
            }
            self.report_base(&mut r, &s.manifest);
        }
        for n in &r.stale {
            self.stale_line(n);
        }
        let mut check = None;
        if images {
            check = Some(self.report_images(&mut r, &folder, base)?);
        } else {
            self.report_behind(&folder)?;
        }
        self.ui.end();
        if r.new_base || r.new_lock {
            // the warning of --rebuild says more than the effect of a later up
            if !rebuild {
                self.report_effect(&r, new.is_some().then_some(folder.as_str()));
            }
            if a.dry_run {
                return Ok(());
            }
            if !a.yes && !sys::stdin_is_tty() {
                // UQ-03: the scope of this run as options
                let mut opts = String::new();
                for (given, opt) in [
                    (!images, " --base"),
                    (!base, " --images"),
                    (a.rebuild, " --rebuild"),
                ] {
                    opts += if given { opt } else { "" };
                }
                return Err(fail_hint(
                    "no terminal for the question; nothing was changed",
                    format!("run '{} update{opts} --yes' to apply the changes", prog()),
                ));
            }
            if rebuild {
                self.rebuild_warning();
            }
            if !a.yes {
                // UQ-01: also an empty answer and the end of input change nothing
                let answer = self.ui.ask("Apply? [y/N] ")?.to_lowercase();
                if answer != "y" && answer != "yes" {
                    return Ok(());
                }
            }
        } else if rebuild {
            self.rebuild_warning();
        }
        if a.dry_run {
            return Ok(());
        }
        if rebuild {
            // CM-05: down with the old compose files, so that a service the new base
            // removes or renames goes too; pm down takes the lock itself
            self.release_lock();
            if sys::run(self.own_command("down")?)? != 0 {
                return Err(Error::Exit(1));
            }
            self.acquire_lock()?;
        }
        self.update_apply(&r, new, check)?;
        // pm up of --rebuild takes the lock itself
        self.release_lock();
        if refused {
            // the messages of ST-02, against the base as it is now
            return self.check_stale("refuse");
        }
        if rebuild {
            self.update_rebuild()
        } else {
            Ok(())
        }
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
        assert!(r.same && r.changed.is_empty());
        r.compare(&manifest(&[
            ("a", "1"),
            ("b", "2"),
            ("d", "1"),
            ("images/x/VERSION", "2"),
        ]));
        assert!(!r.same);
        let list: Vec<_> = r
            .changed
            .iter()
            .map(|(f, how)| (f.as_str(), *how))
            .collect();
        assert_eq!(list, [("b", ""), ("c", "removed"), ("d", "added")]);
    }
}
