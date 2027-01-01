//! update: newer images, in IMAGES.lock or for the shared proxy (CM-05, UP, UQ of
//! docs/spec-layout-v2.md)

use crate::app::{App, prog};
use crate::cli::UpdateArgs;
use crate::container::PROXY;
use crate::error::{Result, fail_hint};
use crate::images::{ImageCheck, SharedImage, State, image_repo, image_var, short_digest};
use crate::shared::newer_text;
use crate::sys;
use crate::ui::{Kind, outln, wrap};

/// What an update found
#[derive(Default)]
struct Report {
    /// The services that the next up recreates
    recreate: Vec<&'static str>,
    new_lock: bool,
    /// The newer image of the shared proxy
    pull: Option<String>,
}

impl App {
    /// UQ-11, IL-02: an image as "<tag> (<date or digest>)" for the default image,
    /// else "<digest> (<date>)"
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

    /// UQ-08: checks the images and prints a line per image; a failed lookup ends the
    /// update before any change
    fn report_images(&mut self, r: &mut Report) -> Result<ImageCheck> {
        self.ui
            .working("images", "Checking", "the registry for newer images");
        self.check_mode()?;
        let mut check = self.check_images()?;
        let mut shared = None;
        if self.is_shared() && check.error.is_none() {
            shared = Some(self.check_shared_image(None)?);
        }
        if let Some(SharedImage::Failed(e)) = &shared {
            check.error = Some(e.clone());
        }
        if let Some(e) = &check.error {
            return Err(fail_hint(
                format!("cannot check the images: {e}; nothing was changed"),
                format!(
                    "check the network and the login of the registry, then run '{} update' again",
                    prog()
                ),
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
                    // the tag is enough, as the digest is the locked one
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

    /// UQ-05: the text below the report: the services that the next up recreates,
    /// and the loss of files in the agent when it is one of them
    fn report_effect(&mut self, r: &Report) {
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
        if r.recreate.contains(&"agent") {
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

    /// CM-05, UQ: checks the images, reports all changes, asks once, and applies them.
    /// Nothing changes before the answer
    pub fn update(&mut self, a: &UpdateArgs) -> Result<()> {
        if a.dry_run {
            // OUT-10 CM-05: every line of a dry run starts with the prefix
            self.ui.dry = "DRY-RUN MODE - ";
        }
        self.load_config()?;
        self.enter_project()?;
        // CMD-33, UQ-07: no lifecycle command may run until the changes are done;
        // --dry-run writes nothing
        if !a.dry_run {
            self.acquire_lock()?;
        }
        self.ui.columns_for(
            &["images", "agent", "proxy", "IMAGES.lock"],
            &["Checking", "Not locked", "Up to date"],
        );
        self.ui.hold();
        let mut r = Report::default();
        let check = self.report_images(&mut r)?;
        self.ui.end();
        if !r.new_lock && r.pull.is_none() {
            return Ok(());
        }
        self.report_effect(&r);
        if a.dry_run {
            return Ok(());
        }
        if !a.yes && !sys::stdin_is_tty() {
            return Err(fail_hint(
                "no terminal for the question; nothing was changed",
                format!("run '{} update --yes' to apply the changes", prog()),
            ));
        }
        // UQ-01: also an empty answer and the end of input change nothing
        if !a.yes && !self.ui.confirm("Apply? [y/N] ")? {
            return Ok(());
        }
        if r.new_lock {
            check.write_lock(&self.root)?;
            self.ui.ok("IMAGES.lock", "Written", "");
        }
        if let Some(image) = &r.pull {
            self.pull_image(image)?;
            self.ui.ok(PROXY, "Pulled", image);
        }
        Ok(())
    }
}
