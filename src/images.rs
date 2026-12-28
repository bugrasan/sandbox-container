//! The images of the services (IM), local builds (BI), and the image lock
//! sbx-local/IMAGES.lock with its check (IL, RD, LF of docs/spec-layout-v2.md)

use std::collections::{BTreeMap, HashMap};
use std::process::Command;

use serde::Deserialize;
use serde_json::{Map, json};

use crate::app::{App, default_image, prog};
use crate::compose::{escape, run_config};
use crate::error::{IoContext, Result, fail_hint, usage_hint};
use crate::sys::{self, re, real, within};
use crate::ui::Message;

/// The services in the order of the lock
pub const SERVICES: [&str; 3] = ["agent", "proxy", "broker"];
pub const LOCK_FILE: &str = "sbx-local/IMAGES.lock";
/// RD-01: the first Podman whose API looks up the digest of an image in its
/// registry
pub const PODMAN_MIN: &str = "6.2";

/// The image variable of a service (IM-01)
pub fn image_var(service: &str) -> String {
    format!("SBX_{}_IMAGE", service.to_uppercase())
}

/// How `resolve_images` treats invalid settings
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// An invalid key counts as unset, and a malformed record is skipped
    Lax,
    /// up and validate: both are problems, and a lock that differs from the key or
    /// the base warns
    Check,
    /// Keys only
    Build,
    /// As build, but a missing Dockerfile below sbx-base/ is no problem (CM-05)
    Prefetch,
}

/// The step of IM-04 that chose an image
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Step {
    Env,
    Build,
    Published,
}

/// The image of a service
#[derive(Clone)]
pub struct Image {
    pub name: &'static str,
    pub image: String,
    pub step: Step,
    pub pull: String,
    /// Build context and Dockerfile of a build (BI-01)
    pub context: String,
    pub dockerfile: String,
}

impl Image {
    pub fn var(&self) -> String {
        image_var(self.name)
    }
}

/// IMAGES.lock (IM-05): variable to reference and pinned reference
#[derive(Default)]
pub struct ImageLock {
    pub records: BTreeMap<String, (String, String)>,
    /// The numbers of the malformed lines
    pub bad: Vec<usize>,
}

impl ImageLock {
    fn parse(text: &str) -> Self {
        let form = re!(
            r"^(SBX_AGENT_IMAGE|SBX_PROXY_IMAGE|SBX_BROKER_IMAGE)\t(\S+)\t([^\s@]+@sha256:[0-9a-f]{64})$"
        );
        let mut l = ImageLock::default();
        for (i, line) in text.lines().enumerate() {
            if line.trim().is_empty() || line.starts_with('#') {
                continue;
            }
            match form.captures(line) {
                Some(c) => {
                    l.records.insert(c[1].into(), (c[2].into(), c[3].into()));
                }
                None => l.bad.push(i + 1),
            }
        }
        l
    }

    /// The lock of the project in folder `root`
    pub fn read(root: &str) -> Result<Self> {
        let file = format!("{root}/{LOCK_FILE}");
        if !sys::is_file(&file) {
            return Ok(Self::default());
        }
        let text = std::fs::read(file).or_fail(format!("cannot read {LOCK_FILE}"))?;
        Ok(Self::parse(&String::from_utf8_lossy(&text)))
    }
}

/// The repository of image reference `r`: without its tag or digest
pub fn image_repo(r: &str) -> &str {
    let r = r.split('@').next().unwrap_or_default();
    match r.rfind(':') {
        Some(i) if !r[i..].contains('/') => &r[..i],
        _ => r,
    }
}

/// UQ-11: the short form of the digest of a pin: its first 7 hex digits
pub fn short_digest(pin: &str) -> &str {
    let d = pin.rsplit("@sha256:").next().unwrap_or_default();
    d.get(..7).unwrap_or(d)
}

fn valid_policy(p: &str) -> bool {
    re!("^(always|never|missing|build|daily|weekly|every_([0-9]+(ns|us|ms|s|m|h|d|w))+)$")
        .is_match(p)
}

/// IL-03: true when a pull policy checks the registry again and again, so it
/// asks for a moving tag; a digest never changes and would make it useless
fn moving_policy(p: &str) -> bool {
    valid_policy(p) && (["always", "daily", "weekly"].contains(&p) || p.starts_with("every_"))
}

fn bad_image_key(section: &str, value: &str) -> Message {
    (
        format!("[{section}] image '{value}' is invalid"),
        "use an image name without whitespace".into(),
    )
}

pub fn dockerfile_missing(folder: &str, section: &str) -> Message {
    (
        format!("{folder}/Dockerfile missing"),
        format!("add it, or change build in [{section}]"),
    )
}

/// BI-02: the version in the local tag of an image that is built from a folder:
/// the first line of its VERSION, without that file "custom"
pub fn build_version(folder: &str) -> String {
    let text = sys::read(&format!("{folder}/VERSION")).unwrap_or_default();
    let v: String = text
        .lines()
        .next()
        .unwrap_or_default()
        .split_whitespace()
        .collect();
    if v.is_empty() { "custom".into() } else { v }
}

impl App {
    /// IL-01: the reference that the lock holds for a default image: its
    /// repository with the version of base folder `base` (sbx-base/ or a fetched
    /// snapshot)
    pub fn default_reference(&self, service: &str, base: &str) -> Result<String, Message> {
        let f = format!("images/{service}/VERSION");
        let text = sys::read(&format!("{base}/{f}"));
        // a CRLF file: CI drops the CR as well, so the tag has none
        let ver = text
            .as_deref()
            .ok()
            .and_then(|t| t.lines().next())
            .unwrap_or_default();
        if re!(r"^[0-9]+\.[0-9]+\.[0-9]+$").is_match(ver) {
            return Ok(format!("{}:{ver}", image_repo(&default_image(service))));
        }
        let (place, fix) = if base == self.base_dir() {
            (format!("sbx-base/{f}"), self.update_base())
        } else {
            let fix = "correct it in the base repo, or change base_ref".to_string();
            (format!("{f} of the fetched base"), fix)
        };
        let msg = match text {
            Ok(_) => format!("{place} holds '{ver}', not a version X.Y.Z"),
            Err(_) => format!("{place} is missing"),
        };
        Err((msg, fix))
    }

    /// The absolute path of a build folder
    pub fn build_path(&self, folder: &str) -> String {
        match folder.starts_with('/') {
            true => folder.into(),
            false => format!("{}/{folder}", self.root),
        }
    }

    /// BI-01, BI-02: the build of service `i` from `folder` with its local tag;
    /// false when the Dockerfile is missing, a problem with `strict`. The context
    /// of a folder below sbx-base/images/ is sbx-base/
    fn build_folder(&mut self, i: &mut Image, folder: &str, strict: bool) -> Result<bool> {
        let b = match folder.trim_end_matches('/') {
            "" => "/",
            b => b,
        };
        let abs = self.build_path(b);
        if !sys::is_file(format!("{abs}/Dockerfile")) {
            if strict {
                let (msg, hint) = dockerfile_missing(b, i.name);
                self.ui.problem(msg, hint)?;
            }
            return Ok(false);
        }
        let images = format!("{}/images", real(&self.base_dir()));
        let r = real(&abs);
        i.context = if r != images && within(&r, &images) {
            self.base_dir()
        } else {
            abs.clone()
        };
        i.dockerfile = format!("{abs}/Dockerfile");
        i.image = format!(
            "localhost/sbx-{}:{}-{}",
            i.name,
            self.name,
            build_version(&abs)
        );
        i.step = Step::Build;
        Ok(true)
    }

    /// IM-03, IM-04: finds the image of every service
    pub fn resolve_images(&mut self, mode: Mode) -> Result<()> {
        let lock = ImageLock::read(&self.root)?;
        if mode == Mode::Check {
            for n in &lock.bad {
                let hint = format!("run '{} update --images'", prog());
                self.ui
                    .problem(format!("{LOCK_FILE}:{n}: malformed record"), hint)?;
            }
        }
        self.ui.warn_hold();
        let mut images = Vec::new();
        for name in SERVICES {
            images.push(self.resolve_image(name, mode, &lock)?);
        }
        self.ui.warn_flush();
        self.rt.images = images;
        Ok(())
    }

    /// IL-04: whether a service has a container: the broker is locked also while it
    /// is off, but not running
    pub fn image_runs(&self, name: &str) -> bool {
        name != "broker" || self.broker_set_on()
    }

    /// The images of this run, that of the broker only with it on
    pub fn active_images(&self) -> impl Iterator<Item = &Image> {
        let on = self.rt.broker;
        self.rt
            .images
            .iter()
            .filter(move |i| i.name != "broker" || on)
    }

    fn resolve_image(&mut self, name: &'static str, mode: Mode, lock: &ImageLock) -> Result<Image> {
        let keys = mode != Mode::Lax;
        let mut pull = self.setting(name, "pull_policy");
        if !valid_policy(&pull) {
            if keys {
                self.ui.problem(
                    format!("[{name}] pull_policy '{pull}' is invalid"),
                    "use always, never, missing, build, daily, weekly, or every_<duration>",
                )?;
            }
            pull = "missing".into();
        }
        let mut i = Image {
            name,
            image: String::new(),
            step: Step::Published,
            pull,
            context: String::new(),
            dockerfile: String::new(),
        };
        // step 1: the caller's variable ignores build and the lock
        if let Some(v) = sys::env(&i.var()) {
            i.image = v;
            i.step = Step::Env;
            return Ok(i);
        }
        let mut key = self.get(name, "image");
        if let Some(v) = key.clone().filter(|v| v.contains(char::is_whitespace)) {
            if keys {
                let (msg, hint) = bad_image_key(name, &v);
                self.ui.problem(msg, hint)?;
            }
            key = None;
        }
        let build = self.get(name, "build");
        if build.is_none() && keys && self.is_set_in_file(name, "build") {
            self.ui.problem(
                format!("[{name}] build '' is invalid"),
                "use a folder that holds a Dockerfile",
            )?;
        }
        // step 2: a build; the Dockerfile of the broker counts only with it on
        if let Some(b) = build {
            let mut strict = keys && self.image_runs(name);
            // CM-05: before the fetch of update --rebuild, the new base may add a
            // Dockerfile in sbx-base/ or a folder below it, which is checked later
            if mode == Mode::Prefetch
                && within(&real(&self.build_path(&b)), &real(&self.base_dir()))
            {
                strict = false;
            }
            if self.build_folder(&mut i, &b, strict)? {
                i.image = key.unwrap_or(i.image);
                return Ok(i);
            }
        }
        // step 3: the image key or the default, pinned by its lock record
        let var = i.var();
        let reference = key.clone().unwrap_or_else(|| default_image(name));
        i.image = reference.clone();
        let Some((locked, pin)) = lock.records.get(&var) else {
            return Ok(i);
        };
        let warns = mode == Mode::Check && self.image_runs(name);
        let fix = format!("run '{} update --images'", prog());
        let mut problem = None;
        if moving_policy(&i.pull) {
            // IL-03: not locked; a record is left from before the key was set
            problem = Some((
                format!(
                    "IMAGES.lock pins {locked}, but pull_policy is {}; using {reference}",
                    i.pull
                ),
                fix,
            ));
        } else if key.is_some() && *locked == reference {
            i.image = pin.clone();
        } else if key.is_none() && image_repo(locked) == image_repo(&reference) {
            // UP-A2: the default image stays locked when the base has another
            // version, so an update of the base alone recreates no container
            i.image = pin.clone();
            match self.default_reference(name, &self.base_dir()) {
                Err(e) => problem = Some(e),
                Ok(r) if r != *locked => {
                    let msg = format!(
                        "IMAGES.lock pins {locked}, not {r} of sbx-base/; using the locked image"
                    );
                    problem = Some((msg, fix));
                }
                Ok(_) => {}
            }
        } else {
            problem = Some((format!("IMAGES.lock pins {locked}, not {reference}"), fix));
        }
        if let Some((msg, hint)) = problem.filter(|_| warns) {
            self.ui.check_warn(&var, msg, hint);
        }
        Ok(i)
    }

    /// BI-04: the services with a build key, the broker only with it on; none is
    /// the usage error of build (DF9)
    pub fn build_services(&mut self) -> Result<Vec<&'static str>> {
        let v: Vec<_> = self
            .active_images()
            .filter(|i| i.step == Step::Build)
            .map(|i| i.name)
            .collect();
        if v.is_empty() {
            self.ui.cmd_name = if self.ui.cmd_name.starts_with("pm ") {
                "pm build"
            } else {
                "build"
            }
            .into();
            // UP-A5: --build is often tried to get newer images, which update does
            return Err(usage_hint(
                "nothing to build; the images are published ones",
                format!(
                    "run '{} update' to get newer images, or set build in [agent], [proxy], or [broker] of sbxctr.toml",
                    prog()
                ),
            ));
        }
        Ok(v)
    }

    /// The runtime key, podman or docker
    pub fn runtime(&self) -> Result<String> {
        let r = self.setting("project", "runtime");
        if r == "podman" || r == "docker" {
            return Ok(r);
        }
        Err(fail_hint(
            format!("runtime is '{r}'"),
            "use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)",
        ))
    }
}

// --- the check against the registry ---

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    Skipped,
    Unlocked,
    UpToDate,
    /// The same reference with another digest
    Rebuilt,
    /// Another reference
    Outdated,
}

impl State {
    pub fn text(self) -> &'static str {
        match self {
            State::Skipped => "Skipped",
            State::Unlocked => "Unlocked",
            State::UpToDate => "Up to date",
            State::Rebuilt => "Rebuilt",
            State::Outdated => "Outdated",
        }
    }
}

/// The result of the check for one image
#[derive(Clone)]
pub struct Checked {
    pub name: &'static str,
    pub state: State,
    /// Why it is skipped
    pub why: String,
    /// The reference (IL-01, IL-02) and its pin <repo>@sha256:<hex>
    pub reference: String,
    pub pin: String,
    /// For a changed image, the build dates of the locked and the new digest,
    /// YYYY-MM-DD or empty
    pub old_date: String,
    pub new_date: String,
}

pub struct ImageCheck {
    pub images: Vec<Checked>,
    pub lock: ImageLock,
    /// The error of a failed lookup of the digests (UQ-08)
    pub error: Option<String>,
}

#[derive(Deserialize)]
struct Index {
    #[serde(default)]
    manifests: Vec<IndexEntry>,
}

#[derive(Deserialize)]
struct IndexEntry {
    #[serde(default)]
    platform: Platform,
    #[serde(default)]
    annotations: HashMap<String, String>,
}

#[derive(Deserialize, Default)]
struct Platform {
    #[serde(default)]
    os: String,
}

/// RD-02: the build date of an image index: that of the first platform entry
/// that has one; an attestation entry has the platform unknown
fn index_date(text: &str) -> Option<String> {
    let index: Index = serde_json::from_str(text).ok()?;
    let date = index
        .manifests
        .iter()
        .filter(|m| m.platform.os != "unknown")
        .find_map(|m| m.annotations.get("org.opencontainers.image.created"))?;
    sys::first_match(re!("^[0-9]{4}-[0-9]{2}-[0-9]{2}"), date)
}

/// The build date of a pin; empty on a failure: an image without a date is no
/// error
fn image_date(pin: &str) -> Result<String> {
    let mut cmd = Command::new("podman");
    cmd.args(["manifest", "inspect", pin]);
    let o = sys::capture(cmd)?;
    Ok(if o.code == 0 {
        index_date(&o.out).unwrap_or_default()
    } else {
        String::new()
    })
}

/// PV-04: the version of the Podman server, which on macOS runs in the Podman
/// machine and answers the registry requests, else that of the client
pub fn podman_version() -> Result<String> {
    let mut cmd = Command::new("podman");
    cmd.args(["version", "--format", "{{.Server.Version}}"]);
    let o = sys::capture(cmd)?;
    let v = sys::first_match(re!(r"[0-9]+(\.[0-9]+)+"), &o.out).filter(|_| o.code == 0);
    Ok(v.unwrap_or_else(|| sys::tool_version("podman")))
}

impl App {
    /// IL-03: why the image of a service is not locked
    pub fn unlocked_reason(&self, name: &str) -> Option<String> {
        let image = self.setting(name, "image");
        let set = self.get(name, "image").is_some();
        let pull = self.setting(name, "pull_policy");
        if sys::env(&image_var(name)).is_some() {
            Some(format!("set by {}", image_var(name)))
        } else if self.get(name, "build").is_some() {
            Some("built locally".into())
        } else if set && image.starts_with("localhost/") {
            Some("local image".into())
        } else if set && image.contains('@') {
            Some("already has a digest".into())
        } else if moving_policy(&pull) {
            Some(format!("pull_policy is {pull}"))
        } else {
            None
        }
    }

    /// Makes Compose ask the engine of the runtime key. A Podman that cannot look
    /// up digests fails here, as its own error is only "Not Found" (PV-02); `alt`
    /// is another way for the hint that needs no lookup
    fn check_engine(&mut self, alt: &str) -> Result<()> {
        if self.runtime()? != "podman" {
            return Ok(());
        }
        if !sys::has("podman") {
            return Err(fail_hint("podman not found", self.tool_fix()));
        }
        let v = podman_version()?;
        if !sys::version_ge(&v, PODMAN_MIN) {
            let v = sys::known(&v);
            let fix = sys::install_fix(&format!("podman {PODMAN_MIN} or later"));
            return Err(fail_hint(
                format!("podman {v} cannot look up image digests; {PODMAN_MIN} or later is needed"),
                format!("{fix}{alt}"),
            ));
        }
        self.podman_host(true)
    }

    /// RD-01: the pin of each reference, with one request to the engine and no
    /// download, or the last line of the error
    fn image_digests(
        &self,
        refs: &[(&'static str, String)],
    ) -> Result<Result<HashMap<&'static str, String>, String>> {
        let services: Map<_, _> = refs
            .iter()
            .map(|(n, r)| (n.to_string(), json!({"image": escape(r)})))
            .collect();
        let text = json!({"name": "sbxctr", "services": services}).to_string();
        let dir = sys::temp_dir("sbxctr.").tempdir();
        let file = dir.and_then(|d| {
            let f = d.path().join("compose.yaml");
            std::fs::write(&f, text)?;
            Ok((d, f))
        });
        let Ok((_dir, file)) = file else {
            let tmp = std::env::temp_dir();
            return Ok(Err(format!(
                "cannot create a temp folder in {}",
                tmp.display()
            )));
        };
        let mut cmd = self.compose(["config", "--resolve-image-digests", "--format", "json"]);
        cmd.env("COMPOSE_FILE", file).current_dir(&self.root);
        let found = match run_config(cmd)? {
            Ok(c) => c.services,
            Err(e) if e.is_empty() => return Ok(Err("docker-compose config failed".into())),
            Err(e) => return Ok(Err(e)),
        };
        let mut pins = HashMap::new();
        for (name, reference) in refs {
            let image = found.get(*name).and_then(|s| s.image.as_deref());
            let image = image.unwrap_or_default();
            let Some(digest) = sys::first_match(re!("@sha256:[0-9a-f]{64}$"), image) else {
                return Ok(Err(format!(
                    "docker-compose returned no digest for {reference}"
                )));
            };
            pins.insert(*name, format!("{}{digest}", image_repo(image)));
        }
        Ok(Ok(pins))
    }

    /// RD-01, RD-02: compares IMAGES.lock with the registry for the images of base
    /// folder `base` (sbx-base/ or a fetched snapshot), also of the broker while
    /// it is off (IL-04). Downloads and changes nothing. A failed lookup is in the
    /// result; a wrong setup is an error
    pub fn check_images(&mut self, base: &str, alt: &str) -> Result<ImageCheck> {
        // the check repairs a malformed lock, so a bad record is no error here
        let lock = ImageLock::read(&self.root)?;
        let mut images = Vec::new();
        for name in SERVICES {
            let mut c = Checked {
                name,
                state: State::Skipped,
                why: self.unlocked_reason(name).unwrap_or_default(),
                reference: String::new(),
                pin: String::new(),
                old_date: String::new(),
                new_date: String::new(),
            };
            if c.why.is_empty() {
                c.reference = match self.get(name, "image") {
                    Some(v) if v.contains(char::is_whitespace) => {
                        return Err(bad_image_key(name, &v).into());
                    }
                    Some(v) => v,
                    None => self.default_reference(name, base)?,
                };
            }
            images.push(c);
        }
        let mut check = ImageCheck {
            images,
            lock,
            error: None,
        };
        let refs: Vec<_> = check
            .images
            .iter()
            .filter(|c| c.why.is_empty())
            .map(|c| (c.name, c.reference.clone()))
            .collect();
        if refs.is_empty() {
            return Ok(check);
        }
        if !sys::has("docker-compose") {
            return Err(fail_hint("docker-compose not found", self.tool_fix()));
        }
        self.check_engine(alt)?;
        let pins = match self.image_digests(&refs)? {
            Ok(p) => p,
            Err(e) => {
                check.error = Some(e);
                return Ok(check);
            }
        };
        for c in &mut check.images {
            let Some(pin) = pins.get(c.name) else {
                continue;
            };
            c.pin = pin.clone();
            let digest = |p: &str| p.rsplit('@').next().unwrap_or_default().to_string();
            let old = check.lock.records.get(&image_var(c.name));
            c.state = match old {
                None => State::Unlocked,
                Some((r, _)) if *r != c.reference => State::Outdated,
                Some((_, p)) if digest(p) != digest(pin) => State::Rebuilt,
                Some(_) => State::UpToDate,
            };
        }
        Ok(check)
    }
}

impl ImageCheck {
    /// The build dates of the changed images, which only a report shows; each is a
    /// request to the registry, so all run at once
    pub fn load_dates(&mut self) -> Result<()> {
        let lock = &self.lock;
        std::thread::scope(|s| {
            let changed = self
                .images
                .iter_mut()
                .filter(|c| matches!(c.state, State::Unlocked | State::Rebuilt | State::Outdated));
            let lookups: Vec<_> = changed
                .map(|c| {
                    let old = lock.records.get(&image_var(c.name)).map(|(_, p)| p);
                    let new = c.pin.clone();
                    let new = s.spawn(move || image_date(&new));
                    let old = old.map(|p| s.spawn(move || image_date(p)));
                    (c, new, old)
                })
                .collect();
            for (c, new, old) in lookups {
                c.new_date = new.join().expect("no panic")?;
                if let Some(old) = old {
                    c.old_date = old.join().expect("no panic")?;
                }
            }
            Ok(())
        })
    }

    /// The record that stays although its image is skipped: a variable of the
    /// environment holds for one command only (IL-03)
    pub fn kept(&self, name: &str) -> Option<&(String, String)> {
        let var = image_var(name);
        sys::env(&var).and_then(|_| self.lock.records.get(&var))
    }

    /// LF-01, LF-03: writes IMAGES.lock by a rename, so that no other command
    /// reads half a file. Any other skipped image gets no record. `done` is what
    /// the command has already done, for the error
    pub fn write_lock(&self, root: &str, done: &str) -> Result<()> {
        let mut text = String::from("# sbxctr image lock\n");
        for c in &self.images {
            let var = image_var(c.name);
            if !c.pin.is_empty() {
                text += &format!("{var}\t{}\t{}\n", c.reference, c.pin);
            } else if let Some((r, p)) = self.kept(c.name) {
                text += &format!("{var}\t{r}\t{p}\n");
            }
        }
        sys::write_atomic(&format!("{root}/{LOCK_FILE}"), &text).map_err(|_| {
            let mut fix = "check that you can write to sbx-local/".to_string();
            let mut msg = format!("cannot write {LOCK_FILE}");
            if !done.is_empty() {
                msg += &format!("; {done}");
                fix += &format!(", then run '{} update --images'", prog());
            }
            fail_hint(msg, fix)
        })
    }
}

/// The check without update, for the bats suite: __check-images [<base> [write_lock]]
#[cfg(feature = "test-hooks")]
pub fn check_command(app: &mut App, args: &[String]) -> Result<()> {
    app.load_config()?;
    app.load_context()?;
    let base = args.first().cloned().unwrap_or(app.base_dir());
    let mut check = app.check_images(&base, "")?;
    if let Some(e) = &check.error {
        crate::ui::outln(&format!("failed: {e}"));
        return Err(crate::error::Error::Exit(3));
    }
    check.load_dates()?;
    for c in &check.images {
        let fields = [
            c.name,
            c.state.text(),
            &c.reference,
            &c.pin,
            &c.why,
            &c.old_date,
            &c.new_date,
        ];
        crate::ui::outln(&fields.join("|"));
    }
    match args.get(1) {
        Some(a) => {
            if a.contains("LOCK_BAD") {
                crate::ui::outln(&format!("bad: {}", check.lock.bad.len()));
            }
            check.write_lock(&app.root, "")
        }
        None => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repositories_and_digests() {
        assert_eq!(image_repo("ghcr.io/a/b:1"), "ghcr.io/a/b");
        assert_eq!(image_repo("localhost:5000/a"), "localhost:5000/a");
        assert_eq!(image_repo("h:1/a:2@sha256:ff"), "h:1/a");
        assert_eq!(short_digest("a@sha256:0123456789"), "0123456");
    }

    #[test]
    fn only_moving_policies_are_not_locked() {
        for p in ["always", "daily", "weekly", "every_12h", "every_1d2h"] {
            assert!(moving_policy(p), "{p}");
        }
        for p in ["never", "missing", "build", "every_", "every_x", "Always"] {
            assert!(!moving_policy(p), "{p}");
        }
    }

    #[test]
    fn the_lock_keeps_valid_records() {
        let pin = format!("r@sha256:{}", "a".repeat(64));
        let l = ImageLock::parse(&format!(
            "# c\n\nSBX_AGENT_IMAGE\tr:1\t{pin}\nSBX_X\tr\t{pin}\n"
        ));
        assert_eq!(l.records["SBX_AGENT_IMAGE"], ("r:1".into(), pin));
        assert_eq!(l.bad, [4]);
    }

    #[test]
    fn the_date_comes_from_a_platform_entry() {
        let text = r#"{"manifests":[
          {"platform":{"os":"unknown"},"annotations":{"org.opencontainers.image.created":"2020-01-01T0"}},
          {"platform":{"os":"linux"}},
          {"platform":{"os":"linux"},"annotations":{"org.opencontainers.image.created":"2026-02-03T04:05:06Z"}}]}"#;
        assert_eq!(index_date(text).as_deref(), Some("2026-02-03"));
        assert_eq!(index_date("{}"), None);
    }
}
