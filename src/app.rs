//! The state of a command: the settings, the project, and its paths

use std::process::Command;
use std::sync::OnceLock;

use crate::config::{self, Scope, Unreadable, Values, find_key};
use crate::error::{Result, fail, fail_hint};
use crate::lock::Lock;
use crate::pm::Runtime;
use crate::sys::{self, re, within};
use crate::ui::{Kind, Message, Ui};

static PROG: OnceLock<String> = OnceLock::new();

/// The name the program was called with; hints use it, as a project holds no
/// copy (V7-20)
pub fn prog() -> &'static str {
    PROG.get_or_init(|| {
        let arg0 = std::env::args_os().next().unwrap_or_default();
        let name = sys::basename(&arg0.to_string_lossy()).to_string();
        if name.is_empty() {
            "sbxctr".into()
        } else {
            name
        }
    })
}

/// WS-07: the characters of a Compose project name
pub fn valid_name(n: &str) -> bool {
    re!("^[a-z0-9][a-z0-9_-]{0,30}$").is_match(n)
}

pub const NAME_HINT: &str =
    "use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31";

/// RV-15: a valid project name made from a folder name or the last part of a
/// repo URL; empty when no character is left
pub fn suggest_name(from: &str) -> String {
    let n = re!("[^a-z0-9_-]")
        .replace_all(&from.to_lowercase(), "-")
        .into_owned();
    let n = re!("-+").replace_all(&n, "-").into_owned();
    let n: String = n
        .trim_start_matches(|c: char| !c.is_ascii_alphanumeric())
        .chars()
        .take(31)
        .collect();
    n.strip_suffix('-').map(str::to_string).unwrap_or(n)
}

/// The first folder at or above `dir` that holds a file sbxctr.toml
fn nearest_project(dir: &str) -> Option<String> {
    std::path::Path::new(dir)
        .ancestors()
        .find(|d| d.join("sbxctr.toml").is_file())
        .map(|d| d.to_string_lossy().into_owned())
}

/// AD-93: the project above folder `dir` that mounts it into its agent, with the
/// name of the mounted folder
fn agent_folder(dir: &str) -> Option<(String, &'static str)> {
    let mut above = sys::parent(dir);
    while let Some(outer) = nearest_project(&above) {
        let mounts = ["mnt-workspaces", "mnt-home"];
        if let Some(m) = mounts
            .into_iter()
            .find(|m| within(dir, &format!("{outer}/{m}")))
        {
            return Some((outer, m));
        }
        if outer == "/" {
            break;
        }
        above = sys::parent(&outer);
    }
    None
}

/// How the problems of a config file are reported
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Report {
    Warn,
    /// config validate: error status lines (OUT-08)
    Status,
    Quiet,
}

pub struct App {
    pub ui: Ui,
    /// The values of the user file and the project file, once loaded
    pub user: Option<Values>,
    pub project: Option<Values>,
    /// The project folder, once found
    pub root: String,
    /// The valid project name
    pub name: String,
    /// The lifecycle lock, while this command holds it
    pub lock: Option<Lock>,
    /// The settings of a Compose run
    pub rt: Runtime,
}

impl App {
    pub fn new() -> Self {
        App {
            ui: Ui::new(),
            user: None,
            project: None,
            root: String::new(),
            name: String::new(),
            lock: None,
            rt: Runtime::default(),
        }
    }

    // --- settings ---

    /// Loads one config file and reports its problems; returns their number.
    /// They wait for the end of the file, as its key hints decides about their
    /// hints (HN-02)
    pub fn load_file(&mut self, file: &str, scope: Scope, report: Report) -> Result<usize> {
        let mut warnings = Vec::new();
        let values = match config::parse(file, scope) {
            Ok(p) => {
                warnings = p.warnings;
                p.values
            }
            Err(Unreadable(hint)) => {
                match report {
                    Report::Quiet => {}
                    // any other command would run with wrong settings
                    Report::Warn => return Err(fail_hint(format!("cannot read {file}"), hint)),
                    Report::Status => warnings.push(config::Warning {
                        place: file.into(),
                        text: "cannot read the file".into(),
                        hint,
                    }),
                }
                Values::new()
            }
        };
        match scope {
            Scope::User => {
                self.ui.conf_hints = values.get("user.hints").cloned();
                self.user = Some(values);
            }
            Scope::Project => self.project = Some(values),
        }
        let n = warnings.len();
        if report == Report::Status {
            for w in warnings {
                self.ui.line(Kind::Err, &w.place, "Error", &w.text, &w.hint);
            }
        } else if report == Report::Warn {
            self.ui.warn_hold();
            for w in warnings {
                self.ui.warn(format!("{}: {}", w.place, w.text), w.hint);
            }
            self.ui.warn_flush();
        }
        Ok(n)
    }

    /// Loads the user file, and the project file above the current folder, if
    /// any, as settings outside a project still honor it
    pub fn load_config(&mut self) -> Result<()> {
        self.load_config_as(Report::Warn)
    }

    pub fn load_config_as(&mut self, report: Report) -> Result<()> {
        if self.user.is_some() {
            return Ok(());
        }
        self.load_file(&config::user_config_path(), Scope::User, report)?;
        if self.project.is_none() && self.find_root_quiet() {
            self.load_file(&self.project_file(), Scope::Project, report)?;
        }
        Ok(())
    }

    /// The value of a key that is set, in the order of S13.4: env, project
    /// file, user file; empty counts as unset
    pub fn get(&self, section: &str, key: &str) -> Option<String> {
        self.find(section, key).map(|(v, _)| v)
    }

    /// The value of a key that is set, with its source
    fn find(&self, section: &str, key: &str) -> Option<(String, &'static str)> {
        let id = format!("{section}.{key}");
        let env = find_key(section, key).env_value().map(|v| (v, "env"));
        env.or_else(|| Some((file_value(&self.project, &id)?, "project")))
            .or_else(|| Some((file_value(&self.user, &id)?, "user")))
    }

    /// The value of a key, else its default
    pub fn setting(&self, section: &str, key: &str) -> String {
        self.get(section, key)
            .unwrap_or_else(|| find_key(section, key).default_value())
    }

    /// True when a file sets the key, also to an empty value
    pub fn is_set_in_file(&self, section: &str, key: &str) -> bool {
        let id = format!("{section}.{key}");
        [&self.project, &self.user]
            .into_iter()
            .flatten()
            .any(|v| v.contains_key(&id))
    }

    /// The source of the value of a key: env, project, user, or default
    pub fn origin(&self, section: &str, key: &str) -> &'static str {
        self.find(section, key).map_or("default", |(_, from)| from)
    }

    /// Whether the broker key says on, without a check of other values
    pub fn broker_set_on(&self) -> bool {
        self.setting("broker", "enabled") == "on"
    }

    // --- the project ---

    pub fn project_file(&self) -> String {
        format!("{}/sbxctr.toml", self.root)
    }

    pub fn base_dir(&self) -> String {
        format!("{}/sbx-base", self.root)
    }

    pub fn local_dir(&self) -> String {
        format!("{}/sbx-local", self.root)
    }

    pub fn mounts_dir(&self) -> String {
        format!("{}/mnt-home", self.root)
    }

    pub fn ws_dir(&self) -> String {
        format!("{}/mnt-workspaces", self.root)
    }

    /// Sets the project folder: the first one at or above the current folder
    /// that holds a file sbxctr.toml. AD-93: one that the agent of another project
    /// can write counts as none
    pub fn find_root_quiet(&mut self) -> bool {
        match nearest_project(&sys::cwd()) {
            Some(d) if agent_folder(&d).is_none() => {
                self.root = d;
                true
            }
            _ => false,
        }
    }

    pub fn find_root(&mut self) -> Result<()> {
        if self.find_root_quiet() {
            return Ok(());
        }
        if let Some(d) = nearest_project(&sys::cwd())
            && let Some((outer, mount)) = agent_folder(&d)
        {
            return Err(fail_hint(
                format!("{d}/sbxctr.toml is refused: the agent of {outer} can write in {mount}/"),
                format!(
                    "run '{}' in {outer}, or move this project out of it",
                    prog()
                ),
            ));
        }
        Err(fail_hint(
            format!(
                "no project root found: no sbxctr.toml in {} or above",
                sys::cwd()
            ),
            format!(
                "run '{} init --here' in the project folder, or create a project with 'init'",
                prog()
            ),
        ))
    }

    /// Finds the project and loads its file once
    pub fn load_project_config(&mut self) -> Result<()> {
        self.find_root()?;
        if self.project.is_none() {
            self.load_file(&self.project_file(), Scope::Project, Report::Warn)?;
        }
        Ok(())
    }

    /// WS-07: the name from the project file, its only source, or the problem
    /// with its fix
    pub fn read_name(&self) -> Result<String, Message> {
        let name = self
            .project
            .as_ref()
            .and_then(|p| p.get("project.name"))
            .cloned()
            .unwrap_or_default();
        let or_form = |n: String| if n.is_empty() { "<name>".into() } else { n };
        if name.is_empty() {
            let n = or_form(suggest_name(sys::basename(&self.root)));
            return Err((
                format!("[project] name is not set in {}", self.project_file()),
                format!("add name = \"{n}\" under [project]"),
            ));
        }
        if !valid_name(&name) {
            let n = or_form(suggest_name(&name));
            return Err((
                format!("[project] name '{name}' is invalid"),
                format!("{NAME_HINT}; set name = \"{n}\" under [project]"),
            ));
        }
        Ok(name)
    }

    pub fn project_name(&mut self) -> Result<()> {
        self.name = self.read_name()?;
        Ok(())
    }

    /// Loads the project and runs from its root (CM-01); needs no sbx-base/, so
    /// update can fetch a missing one, and no valid name
    pub fn enter_project(&mut self) -> Result<()> {
        self.load_project_config()?;
        std::env::set_current_dir(&self.root).map_err(|e| {
            fail(format!(
                "cannot open {}: {}",
                self.root,
                crate::error::reason(&e)
            ))
        })
    }

    /// The base snapshot must exist (CM-02)
    pub fn need_base(&self) -> Result<()> {
        let base = self.base_dir();
        for (p, ok) in [
            (base.clone(), sys::is_dir(&base)),
            (
                format!("{base}/MANIFEST"),
                sys::is_file(format!("{base}/MANIFEST")),
            ),
        ] {
            if !ok {
                return Err(fail_hint(format!("{p} missing"), self.update_base()));
            }
        }
        Ok(())
    }

    /// What every project command needs: the name (WS-07) and a base snapshot
    /// with a MANIFEST it can read (CM-02)
    pub fn load_context(&mut self) -> Result<crate::base::Manifest> {
        self.enter_project()?;
        self.project_name()?;
        self.need_base()?;
        self.manifest()
    }

    /// The hint of a missing or old base file
    pub fn update_base(&self) -> String {
        format!("run '{} update --base'", prog())
    }

    /// O99: the fix of a required tool that is missing
    pub fn tool_fix(&self) -> String {
        format!("install it; '{} doctor' lists the required tools", prog())
    }

    /// The path of the file that applies for base file `name` (RS-01), relative
    /// to the root
    pub fn find_effective(&self, name: &str) -> Option<String> {
        ["sbx-local", "sbx-base"]
            .into_iter()
            .map(|d| format!("{d}/{name}"))
            .find(|p| sys::is_file(format!("{}/{p}", self.root)))
    }

    /// The problem of a base file that `find_effective` does not find
    pub fn missing_file(&self, name: &str) -> Message {
        (
            format!("{name} missing in sbx-base/ and sbx-local/"),
            self.update_base(),
        )
    }

    pub fn resolve(&self, name: &str) -> Result<String> {
        Ok(self
            .find_effective(name)
            .ok_or_else(|| self.missing_file(name))?)
    }

    /// CM-11: a copied project folder has the same project name, so its commands
    /// would hit the containers of the original. Each container remembers the
    /// folder it was started from: if that is another folder that still exists,
    /// stop. If it is gone, the project was moved, and the containers are its own
    pub fn check_container_folder(&mut self) -> Result<()> {
        if !sys::has("podman") {
            return Err(fail("podman not found"));
        }
        // a stopped Podman machine gets its own message, not a failed lookup
        if sys::is_mac() {
            crate::compose::machine_socket()?;
        }
        let mut cmd = Command::new("podman");
        cmd.args(["ps", "-a", "--filter"])
            .arg(format!("label=com.docker.compose.project={}", self.name))
            .args([
                "--format",
                "{{.Label \"com.docker.compose.project.working_dir\"}}",
            ]);
        let o = sys::capture(cmd)?;
        if !o.err.is_empty() {
            crate::ui::err(&o.err);
        }
        if o.code != 0 {
            return Err(fail(format!(
                "cannot list the containers of '{}'",
                self.name
            )));
        }
        for dir in o.out.lines().filter(|l| l.contains('/')) {
            // the label holds <project folder>/sbx-base or <project folder>/sbx-local
            let dir = dir.rsplit_once('/').map_or("", |(d, _)| d);
            if sys::is_dir(dir) && !sys::same_file(dir, &self.root) {
                return Err(fail_hint(
                    format!("the name '{}' is in use by {dir}", self.name),
                    format!("set another [project] name in {}", self.project_file()),
                ));
            }
        }
        Ok(())
    }
}

/// The value of key `id` in a config file; empty counts as unset
pub fn file_value(v: &Option<Values>, id: &str) -> Option<String> {
    v.as_ref()?.get(id).filter(|v| !v.is_empty()).cloned()
}

/// The default image reference of service `section`
pub fn default_image(section: &str) -> String {
    find_key(section, "image").default_text()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_made_valid() {
        assert_eq!(suggest_name("My App"), "my-app");
        assert_eq!(suggest_name("--x__Y.z-"), "x__y-z");
        assert_eq!(suggest_name("!!!"), "");
        assert_eq!(suggest_name(&"a".repeat(40)).len(), 31);
        assert!(valid_name("a_b-1"));
        assert!(!valid_name("-a"));
    }
}
