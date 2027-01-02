//! The config files (docs/spec-toml-config.md, S13): the key table, the TOML
//! reader, and the generated templates

use std::collections::HashMap;
use std::ops::Range;
use std::sync::OnceLock;

use toml_edit::{Document, Item, TableLike, Value};
use toml_writer::{ToTomlValue, TomlStringBuilder};

use crate::sys::{self, env, home};

pub const DEFAULT_REPO: &str = "bugrasan/sandbox-container";
/// S13.1: [user] only in the user file, the others in both files
pub const SECTIONS: [&str; 5] = ["user", "project", "agent", "proxy", "proxy.credentials"];

/// The default column of a key without a default that must be set
const REQUIRED: &str = "none, required";

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Scope {
    User,
    Project,
}

/// The files that may hold a key
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Files {
    User,
    Project,
    Both,
}

impl Files {
    fn allows(self, scope: Scope) -> bool {
        match self {
            Files::Both => true,
            Files::User => scope == Scope::User,
            Files::Project => scope == Scope::Project,
        }
    }

    pub fn text(self) -> &'static str {
        match self {
            Files::User => "user",
            Files::Project => "project",
            Files::Both => "user, project",
        }
    }
}

pub struct Key {
    pub name: &'static str,
    pub files: Files,
    pub section: &'static str,
    default: &'static str,
    pub help: &'static str,
}

const fn key(
    name: &'static str,
    files: Files,
    section: &'static str,
    default: &'static str,
    help: &'static str,
) -> Key {
    Key {
        name,
        files,
        section,
        default,
        help,
    }
}

const IMAGE: &str = "image of the service";
const ISOLATION: &str = "what separates the service from the host: container, gvisor (needs runsc), or microvm (needs krun and KVM); the last two on Linux only";
const VM_MEMORY: &str = "MiB of memory of the microVM, with isolation = \"microvm\"";
const VM_CPUS: &str = "CPUs of the microVM, with isolation = \"microvm\"";
const PULL: &str = "when up pulls the image: always, never, missing, daily, weekly, every_<d>";

/// The key table (S13.2) in table order; a key of several sections has one row
/// per section
pub const KEYS: &[Key] = {
    use Files::{Both, Project, User};
    &[
        key(
            "code_dir",
            User,
            "user",
            "~/code",
            "folder that holds the project folders",
        ),
        key(
            "install_dir",
            User,
            "user",
            "~/.local/bin",
            "folder that 'install' copies sbxctr to",
        ),
        key(
            "aliases",
            User,
            "user",
            "",
            "extra command names for install and completion, comma-separated",
        ),
        key(
            "hints",
            User,
            "user",
            "on",
            "print a hint line after each error and warning: on or off",
        ),
        key(
            "hint_alias",
            User,
            "user",
            "on",
            "hints and help name an alias that sbxctr was called with: on or off",
        ),
        key(
            "name",
            Project,
            "project",
            REQUIRED,
            "project name, used for the containers",
        ),
        key(
            "runtime",
            Both,
            "project",
            "podman",
            "container runtime for top-level commands: podman or docker",
        ),
        key(
            "relative_worktrees",
            Both,
            "project",
            "on",
            "up sets worktree.useRelativePaths in mnt-workspaces/ repos: on or off",
        ),
        key(
            "down_now_timeout",
            Both,
            "project",
            "3",
            "seconds per container for stop --now and down --now, 1 to 3600",
        ),
        key(
            "working_dir",
            Project,
            "agent",
            "",
            "the agent's working directory, inside /workspaces (empty: the image default)",
        ),
        key(
            "mounts",
            Project,
            "agent",
            "",
            "files and folders of mnt-home/ in the agent: a list of \"<source>:/home/vscode/<target>[:<mode>]\"",
        ),
        key(
            "git_author",
            Both,
            "agent",
            "none",
            "git identity in the agent: none, host (your global git identity), or app",
        ),
        key(
            "git_app_name",
            Both,
            "agent",
            "",
            "git author name when git_author is app",
        ),
        key(
            "git_app_email",
            Both,
            "agent",
            "",
            "git author email when git_author is app",
        ),
        key(
            "image",
            Both,
            "agent",
            "ghcr.io/bugrasan/sbx-agent:2",
            IMAGE,
        ),
        key("isolation", Both, "agent", "container", ISOLATION),
        key("vm_memory", Both, "agent", "4096", VM_MEMORY),
        key("vm_cpus", Both, "agent", "2", VM_CPUS),
        key(
            "mode",
            Both,
            "proxy",
            "shared",
            "shared: one proxy for all projects, with the settings of the user file; dedicated: one for this project",
        ),
        key(
            "image",
            Both,
            "proxy",
            "ghcr.io/bugrasan/sbx-proxy:2",
            IMAGE,
        ),
        key("isolation", Both, "proxy", "container", ISOLATION),
        key("vm_memory", Both, "proxy", "512", VM_MEMORY),
        key("vm_cpus", Both, "proxy", "1", VM_CPUS),
        key("pull_policy", Both, "agent", "missing", PULL),
        key("pull_policy", Both, "proxy", "missing", PULL),
        key(
            "proxy_timeout",
            Both,
            "proxy",
            "60",
            "seconds up and start wait for a healthy proxy, 10 to 600",
        ),
        key(
            "allowed_hosts",
            Both,
            "proxy",
            "",
            "hosts the agent may reach, besides those of the enabled credential files; .example.org also allows all subdomains",
        ),
        key(
            "allowed_hosts_file",
            Both,
            "proxy",
            "",
            "file with the allowed hosts, one per line, instead of allowed_hosts",
        ),
        key(
            "allow_all_hosts",
            Both,
            "proxy",
            "false",
            "open all public hosts on all ports, HTTPS only, for everything in the agent: true or false",
        ),
        key(
            "squid_file",
            Both,
            "proxy",
            "",
            "own squid.conf that replaces the one of the proxy image; you are responsible for its rules",
        ),
        key(
            "folder",
            Both,
            "proxy.credentials",
            "~/.config/sbxctr/credentials.enabled",
            "folder with the enabled credential files; 'cred enable' puts links there",
        ),
        key(
            "age_file",
            Both,
            "proxy.credentials",
            "~/.config/sbxctr/credentials.age",
            "age file with the credentials; 'cred set' writes it",
        ),
        key(
            "age_identity",
            Both,
            "proxy.credentials",
            "",
            "file with your age key for age_file (empty: a passphrase)",
        ),
        key(
            "repo",
            User,
            "proxy.credentials",
            DEFAULT_REPO,
            "Git repo with the files of 'cred install': <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path",
        ),
        key(
            "branch",
            User,
            "proxy.credentials",
            "main",
            "branch, tag, or full commit hash of repo",
        ),
    ]
};

impl Key {
    /// The default as `config keys` shows it
    pub fn default_text(&self) -> String {
        self.default.into()
    }

    /// The default as a value: empty when it is only described, a path without ~
    pub fn default_value(&self) -> String {
        match self.default_text() {
            d if d == REQUIRED => String::new(),
            // next to the config file, also with XDG_CONFIG_HOME
            d if self.is_file() && !d.is_empty() => {
                let name = sys::basename(&d);
                format!("{}/{name}", sys::parent(&user_config_path()))
            }
            d if self.is_path() => sys::expand_home(&d),
            d => d,
        }
    }

    /// Keys whose value starts with ~ or ~/ for $HOME
    fn is_path(&self) -> bool {
        ["code_dir", "install_dir"].contains(&self.name) || self.is_file()
    }

    /// Keys that name a file or a folder; a relative path starts at the folder of the config
    /// file
    fn is_file(&self) -> bool {
        [
            "allowed_hosts_file",
            "squid_file",
            "folder",
            "age_file",
            "age_identity",
        ]
        .contains(&self.name)
    }

    /// Keys for which a wrong value ends the command, as their default can open
    /// more than the user wants, or drops a mount
    fn is_strict(&self) -> bool {
        let words = ["mode", "isolation", "allow_all_hosts"];
        self.is_list() || self.is_file() || words.contains(&self.name)
    }

    /// Keys that hold a list; its value is one item per line
    pub fn is_list(&self) -> bool {
        ["mounts", "allowed_hosts"].contains(&self.name)
    }

    /// The env name (S13.3); none for a key that belongs to one project. It
    /// carries the section for a key of several sections or a general name
    pub fn env_name(&self) -> Option<String> {
        let (name, sec) = (self.name.to_uppercase(), self.section.to_uppercase());
        match self.name {
            "name" | "mounts" | "allowed_hosts" | "allow_all_hosts" => None,
            "image" => Some(crate::images::image_var(self.section)),
            "pull_policy" | "working_dir" | "mode" | "isolation" | "vm_memory" | "vm_cpus" => {
                Some(format!("SBXCTR_{sec}_{name}"))
            }
            "folder" | "age_file" | "age_identity" | "repo" | "branch" => {
                Some(format!("SBXCTR_CREDENTIALS_{name}"))
            }
            _ => Some(format!("SBXCTR_{name}")),
        }
    }

    pub fn env_value(&self) -> Option<String> {
        let v = env(&self.env_name()?)?;
        let v = if self.is_path() {
            sys::expand_home(&v)
        } else {
            v
        };
        // where the command was called, as up goes to the project folder
        Some(match self.is_file() && !v.starts_with('/') {
            true => format!("{}/{v}", *sys::START_DIR),
            false => v,
        })
    }
}

pub fn find_key(section: &str, name: &str) -> &'static Key {
    KEYS.iter()
        .find(|k| k.section == section && k.name == name)
        .expect("key of the table")
}

pub fn user_config_path() -> String {
    let dir = env("XDG_CONFIG_HOME").unwrap_or_else(|| format!("{}/.config", home()));
    format!("{dir}/sbxctr/config.toml")
}

/// None without a home folder, as there is no user file to read or to name then
pub fn user_config() -> Option<String> {
    (env("XDG_CONFIG_HOME").is_some() || env("HOME").is_some()).then(user_config_path)
}

/// HN-09: the value of hint_alias, which can be invalid. Read once, at the first
/// use of prog(), and not with parse(), as its own texts use prog()
pub fn hint_alias() -> &'static str {
    static VALUE: OnceLock<String> = OnceLock::new();
    VALUE.get_or_init(|| {
        let of_file = || {
            let file = user_config().filter(|f| sys::is_file(f))?;
            let text = sys::read(&file).ok()?;
            let doc = Document::parse(text.as_str()).ok()?;
            let value = value(doc.get("user")?.get("hint_alias")?, false).ok()?;
            Some(value).filter(|v| !v.is_empty())
        };
        env("SBXCTR_HINT_ALIAS")
            .or_else(of_file)
            .unwrap_or("on".into())
    })
}

/// The value of [user] hints of the user file, read quietly
pub fn hints_of(file: &str) -> Option<String> {
    let v = parse(file, Scope::User).ok()?.values;
    v.get("user.hints").filter(|v| !v.is_empty()).cloned()
}

// --- reading ---

/// The values of one file by "<section>.<key>"
pub type Values = HashMap<String, String>;

pub struct Warning {
    /// <file> or <file>:<line>
    pub place: String,
    pub text: String,
    pub hint: String,
}

#[derive(Default)]
pub struct Parsed {
    pub values: Values,
    /// The strict keys with a value of a wrong type: dropping one of them would
    /// change the containers without a word (WS-06)
    pub broken: Vec<String>,
    pub warnings: Vec<Warning>,
}

/// Why nothing of a file can be used
pub enum Problem {
    /// S13.1: the user cannot read it; the hint of the error
    Unreadable(String),
    /// S4: it is not valid TOML
    Syntax(Warning),
}

/// Reads config file `file` (S4). A file that is not valid TOML gives no value at
/// all; an unknown key or a value of a wrong type gives a warning, and the others
/// stay (AD-08)
pub fn parse(file: &str, scope: Scope) -> Result<Parsed, Problem> {
    if !sys::is_file(file) {
        return Ok(Parsed::default());
    }
    let text = sys::read(file).map_err(|_| {
        Problem::Unreadable(format!(
            "make it readable for your user, for example 'chmod u+r {file}'"
        ))
    })?;
    let mut r = Reader {
        file,
        text: &text,
        scope,
        out: Parsed::default(),
    };
    let doc = Document::parse(text.as_str()).map_err(|e| {
        let reasons: Vec<&str> = e.message().lines().collect();
        Problem::Syntax(Warning {
            place: format!("{file}:{}", r.line(e.span())),
            text: format!("invalid TOML: {}", reasons.join(", ")),
            hint: "correct this line; text is in double quotes, and a file has each section and each key once".into(),
        })
    })?;
    // each kind is one warning at the place of its first (HN-08)
    let (mut bad_sections, mut bad_keys) = (Unknown::default(), Unknown::default());
    let run = crate::app::prog();
    for (name, item) in doc.iter() {
        let n = r.line_of(doc.as_table(), name);
        let known = SECTIONS
            .into_iter()
            .find(|s| *s == name && !s.contains('.'));
        match (item.as_table_like(), known) {
            (Some(_), Some("user")) if scope == Scope::Project => r.warn(
                n,
                "[user] is allowed in the user file only",
                format!("move it to {}", user_file()),
            ),
            (Some(keys), Some(section)) => {
                for (name, item) in keys.iter() {
                    // a section of a section, such as [proxy.credentials]
                    let sub = format!("{section}.{name}");
                    if let Some(sub) = SECTIONS.into_iter().find(|s| *s == sub)
                        && let Some(keys) = item.as_table_like()
                    {
                        for (name, item) in keys.iter() {
                            r.key(r.line_of(keys, name), sub, name, item, &mut bad_keys);
                        }
                        continue;
                    }
                    r.key(r.line_of(keys, name), section, name, item, &mut bad_keys);
                }
            }
            (Some(_), None) => bad_sections.add(&mut r, n, format!("[{name}]")),
            _ if item.is_array_of_tables() => {
                bad_sections.add(&mut r, n, format!("[[{name}]]"));
            }
            _ => {
                if let Some(k) = KEYS.iter().find(|k| k.name == name && k.is_strict()) {
                    r.out.broken.push(format!("{}.{name}", k.section));
                }
                r.warn(
                    n,
                    format!("key '{name}' before the first section header"),
                    format!("move it below the header of its section; see '{run} config keys'"),
                )
            }
        }
    }
    bad_sections.fill(
        &mut r,
        "sections",
        "; skipping their keys",
        "; skipping its keys",
        &format!("move the keys you need to a section listed by '{run} config keys', then remove the unknown section"),
    );
    bad_keys.fill(
        &mut r,
        "keys",
        "",
        "",
        &format!("see '{run} config keys' for the valid keys, or remove the unknown key"),
    );
    Ok(r.out)
}

/// The syntax error of a file (S4), for a command that reads the values quietly:
/// it would go on with the defaults
pub fn syntax_error(file: &str, scope: Scope) -> Option<Warning> {
    match parse(file, scope) {
        Err(Problem::Syntax(w)) => Some(w),
        _ => None,
    }
}

/// The unknown sections or keys of a file with their lines
#[derive(Default)]
struct Unknown {
    at: usize,
    found: Vec<(usize, String)>,
}

impl Unknown {
    fn add(&mut self, r: &mut Reader, line: usize, name: String) {
        if self.found.is_empty() {
            self.at = r.out.warnings.len();
            r.warn(line, "", "");
        }
        self.found.push((line, name));
    }

    /// Writes the one warning; `fix` gets an s for several
    fn fill(&self, r: &mut Reader, what: &str, more: &str, more_one: &str, fix: &str) {
        let w = match self.found.as_slice() {
            [] => return,
            [(line, name)] => Warning {
                place: format!("{}:{line}", r.file),
                text: format!("unknown {} {name}{more_one}", what.trim_end_matches('s')),
                hint: fix.into(),
            },
            all => {
                let list: Vec<String> = all
                    .iter()
                    .map(|(line, name)| format!("{name} (line {line})"))
                    .collect();
                Warning {
                    place: r.file.into(),
                    text: format!("unknown {what} {}{more}", list.join(", ")),
                    hint: format!("{fix}s"),
                }
            }
        };
        r.out.warnings[self.at] = w;
    }
}

struct Reader<'a> {
    file: &'a str,
    text: &'a str,
    scope: Scope,
    out: Parsed,
}

impl Reader<'_> {
    fn warn(&mut self, line: usize, text: impl Into<String>, hint: impl Into<String>) {
        let place = format!("{}:{line}", self.file);
        self.out.warnings.push(Warning {
            place,
            text: text.into(),
            hint: hint.into(),
        });
    }

    /// The line where a part of the file starts
    fn line(&self, span: Option<Range<usize>>) -> usize {
        sys::line_at(self.text, span.map_or(0, |s| s.start))
    }

    fn line_of(&self, table: &dyn TableLike, name: &str) -> usize {
        self.line(table.get_key_value(name).and_then(|(k, _)| k.span()))
    }

    /// Takes the key `name` of a known section
    fn key(
        &mut self,
        n: usize,
        section: &'static str,
        name: &str,
        item: &Item,
        bad_keys: &mut Unknown,
    ) {
        let rows: Vec<&Key> = KEYS.iter().filter(|k| k.name == name).collect();
        let Some(first) = rows.first() else {
            bad_keys.add(self, n, format!("'{name}'"));
            return;
        };
        if !first.files.allows(self.scope) {
            match self.scope {
                Scope::Project => {
                    self.warn(
                        n,
                        format!("'{name}' is a user setting"),
                        format!("put it in {}", user_file()),
                    );
                }
                Scope::User => self.warn(
                    n,
                    format!("'{name}' is a project setting"),
                    "put it in the sbxctr.toml of the project",
                ),
            }
            return;
        }
        let Some(key) = rows.iter().find(|k| k.section == section) else {
            // it has no effect here, as with a wrong value
            if first.is_strict() {
                self.out.broken.push(format!("{}.{name}", first.section));
            }
            let secs: Vec<String> = rows.iter().map(|k| format!("[{}]", k.section)).collect();
            let list = match secs.as_slice() {
                [a, b] => format!("{a} or {b}"),
                _ => secs.join(", "),
            };
            self.warn(
                n,
                format!("'{name}' is not a key of [{section}]"),
                format!("move it to {list}"),
            );
            return;
        };
        let id = format!("{section}.{name}");
        match value(item, key.is_list()) {
            Err((text, hint)) => {
                if key.is_strict() {
                    self.out.broken.push(id);
                }
                self.warn(n, text, hint);
            }
            Ok(v) => {
                let mut v = if key.is_path() {
                    sys::expand_home(&v)
                } else {
                    v
                };
                if key.is_file() && !v.is_empty() && !v.starts_with('/') {
                    v = format!("{}/{v}", sys::parent(self.file));
                }
                self.out.values.insert(id, v);
            }
        }
    }
}

fn user_file() -> String {
    sys::real(&user_config_path())
}

/// The value of a key as text, or the problem with its hint. A list becomes one
/// item per line
fn value(item: &Item, list: bool) -> Result<String, (&'static str, &'static str)> {
    match item.as_value() {
        Some(Value::Array(a)) if list => {
            let items: Option<Vec<&str>> = a.iter().map(Value::as_str).collect();
            match items {
                Some(v) if !v.iter().any(|s| s.contains('\n')) => Ok(v.join("\n")),
                _ => Err((
                    "the items of the list must be strings of one line",
                    "put each item in double quotes",
                )),
            }
        }
        _ if list => Err((
            "value must be a list",
            "write the items in double quotes between [ and ], separated by commas",
        )),
        Some(Value::Array(_)) => Err((
            "value must not be a list",
            "write one value in double quotes",
        )),
        Some(Value::String(s)) => Ok(s.value().clone()),
        Some(Value::Integer(i)) => Ok(i.value().to_string()),
        Some(Value::Boolean(b)) => Ok(b.value().to_string()),
        _ => Err((
            "value must be text, a whole number, true, or false",
            "put the value in double quotes",
        )),
    }
}

// --- templates ---

/// A TOML basic string
pub fn toml_string(s: &str) -> String {
    TomlStringBuilder::new(s).as_basic().to_toml_value()
}

/// Every section with its keys for one file; the key table is the source, and a
/// key of the other file is left out (S13.5). A key in `values` is active; the
/// others are "#key", without a blank, so they differ from the "# text" of an
/// explanation (AD-84)
fn body(scope: Scope, values: &Values) -> String {
    let mut out = String::new();
    for sec in SECTIONS {
        if scope == Scope::Project && sec == "user" {
            continue;
        }
        out += &format!("\n[{sec}]\n");
        for k in KEYS
            .iter()
            .filter(|k| k.section == sec && k.files.allows(scope))
        {
            out += &format!("# {}\n", k.help);
            match values.get(&format!("{sec}.{}", k.name)) {
                Some(v) => out += &format!("{} = {}\n", k.name, toml_string(v)),
                None => {
                    // working_dir has no default, so its line shows the form
                    let def = match k.name {
                        "working_dir" => "/workspaces/<repo>".into(),
                        "name" => String::new(),
                        "mounts" => {
                            out += "#mounts = [\".claude:/home/vscode/.claude\"]\n";
                            continue;
                        }
                        "allowed_hosts" => {
                            out += &hosts_comment();
                            continue;
                        }
                        _ => k.default_text(),
                    };
                    out += &format!("#{} = \"{def}\"\n", k.name);
                }
            }
        }
    }
    out
}

/// Hosts that common tools need, as a comment that is ready to be changed
fn hosts_comment() -> String {
    let mut out =
        "# no other host is open; take what you need from these, or enable a credential file\n\
         #allowed_hosts = [\n"
            .to_string();
    for line in crate::hosts::example() {
        out += &match line.starts_with('#') {
            true => format!("#  {line}\n"),
            false => format!("#  \"{line}\",\n"),
        };
    }
    out + "#]\n"
}

pub fn user_template() -> String {
    "# sbxctr config file (user); parsed, never sourced; TOML (see INSTRUCTIONS.md)\n\
     # Precedence: command-line option > environment variable SBXCTR_<KEY> > project sbxctr.toml > this file > default\n"
        .to_string()
        + &body(Scope::User, &Values::new())
}

/// The project file with `values` as active lines
pub fn project_template(values: &Values) -> String {
    "# sbxctr project root marker and project config; parsed, never sourced; TOML (see INSTRUCTIONS.md)\n\
     # The folder that holds this file is the project root; the key name in [project] is the project name\n\
     # Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default\n"
        .to_string()
        + &body(Scope::Project, values)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parsed(text: &str, scope: Scope) -> Parsed {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("sbxctr.toml");
        std::fs::write(&f, text).unwrap();
        parse(f.to_str().unwrap(), scope).ok().unwrap()
    }

    /// The line and the text of the error of a file that is not valid TOML
    fn broken(text: &str) -> (String, String) {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("f");
        std::fs::write(&f, text).unwrap();
        match parse(f.to_str().unwrap(), Scope::Project) {
            Err(Problem::Syntax(w)) => (line_in(&w).into(), w.text),
            _ => panic!("not an error: {text}"),
        }
    }

    fn line_in(w: &Warning) -> &str {
        w.place.rsplit(':').next().unwrap()
    }

    #[test]
    fn every_way_to_write_a_key_is_the_same() {
        for text in [
            "[agent]\nimage = \"i\" # x\nmounts = [\"a\", 'b']\n",
            "[agent]\n\"image\" = '''i'''\nmounts = [\n  \"a\", # x\n  'b',\n]\n",
            "agent.image = \"\"\"\ni\"\"\"\nagent.mounts = [\"a\", \"b\"]\n",
            "agent = { image = \"i\", mounts = [\"a\", \"b\"] }\n",
            "\u{feff}[ agent ]\r\nimage = \"\\u0069\"\r\nmounts = [\"a\", \"b\"]\r\n",
        ] {
            let p = parsed(text, Scope::Project);
            assert!(p.warnings.is_empty(), "{text}");
            assert_eq!(p.values["agent.image"], "i", "{text}");
            assert_eq!(p.values["agent.mounts"], "a\nb", "{text}");
        }
        let p = parsed(
            "[proxy]\nproxy_timeout = 1_00\npull_policy = true\n",
            Scope::Project,
        );
        assert_eq!(p.values["proxy.proxy_timeout"], "100");
        assert_eq!(p.values["proxy.pull_policy"], "true");
    }

    #[test]
    fn a_file_that_is_not_toml_gives_no_value() {
        for (text, line) in [
            ("[project]\n\nruntime = podman\n", "3"),
            ("[agent]\nimage = \"a\nmounts = []\n", "2"),
            ("[agent]\nimage =\n", "2"),
            ("[agent]\nimage = \"a\" b\n", "2"),
            ("[agent]\nimage = \"a\\q\"\n", "2"),
            ("[agent]\nimage = \"a\"\nimage = \"b\"\n", "3"),
            ("[agent]\n[proxy]\n[agent]\n", "3"),
            ("[agent]\nnonsense\n", "2"),
            ("[agent\n", "1"),
        ] {
            let (place, reason) = broken(text);
            println!("{text:?} -> {place}: {reason}");
            assert_eq!(place, line, "{text}");
            assert!(reason.starts_with("invalid TOML: "), "{reason}");
            assert!(!reason.contains('\n'), "{reason}");
        }
    }

    #[test]
    fn a_wrong_key_or_value_keeps_the_other_settings() {
        let text = r#"stray = 1
[project]
bogus = 1
runtime = 1.5
"relative_worktrees" = ["x"]
image = "i"
[nope]
a = 1
[[many]]
[agent]
mounts = "a"
git_author = "host"
[agent.sub]
x = 1
[user]
hints = "off"
"#;
        let p = parsed(text, Scope::Project);
        let good = Values::from([("agent.git_author".into(), "host".into())]);
        assert_eq!(p.values, good);
        assert_eq!(p.broken, ["agent.mounts"]);
        let all: Vec<(&str, &str)> = p
            .warnings
            .iter()
            .map(|w| (line_in(w), w.text.as_str()))
            .collect();
        // a warning about several lines names them itself
        let file = p.warnings[1].place.as_str();
        assert_eq!(
            all,
            [
                ("1", "key 'stray' before the first section header"),
                (file, "unknown keys 'bogus' (line 3), 'sub' (line 13)"),
                ("4", "value must be text, a whole number, true, or false"),
                ("5", "value must not be a list"),
                ("6", "'image' is not a key of [project]"),
                (
                    file,
                    "unknown sections [nope] (line 7), [[many]] (line 9); skipping their keys"
                ),
                ("11", "value must be a list"),
                ("15", "[user] is allowed in the user file only"),
            ]
        );
        let p = parsed("[agent]\nmounts = [1]\n", Scope::Project);
        assert_eq!(
            p.warnings[0].text,
            "the items of the list must be strings of one line"
        );
        assert_eq!(p.broken, ["agent.mounts"]);
    }

    #[test]
    fn a_template_reads_back_without_a_warning() {
        let v = Values::from([("project.name".to_string(), "a \"b\"\t\\".to_string())]);
        let p = parsed(&project_template(&v), Scope::Project);
        assert!(p.warnings.is_empty());
        assert_eq!(p.values, v);
        assert!(parsed(&user_template(), Scope::User).values.is_empty());
    }
}
