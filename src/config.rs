//! The config files (docs/spec-toml-config.md, S13): the key table, the TOML
//! reader, and the generated templates

use std::collections::HashMap;

use toml_edit::{DocumentMut, Item, Value};
use toml_writer::{ToTomlValue, TomlStringBuilder};

use crate::sys::{self, VERSION, env, home, re};

pub const DEFAULT_BASE_REPO: &str = "bugrasan/sandbox-container";
/// S13.1: [user] only in the user file, the others in both files
pub const SECTIONS: [&str; 4] = ["user", "project", "agent", "proxy"];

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

const IMAGE: &str = "image name of the service (Compose image)";
const BUILD: &str = "folder with a Dockerfile; set, the service is built (Compose build)";
const PULL: &str = "Compose pull policy: always, never, missing, build, daily, weekly, every_<d>";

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
            "folder that 'install' copies sbxctr.sh to",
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
            "base_repo",
            Both,
            "project",
            DEFAULT_BASE_REPO,
            "Git repo of sbx-base/: <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path",
        ),
        key(
            "base_ref",
            Both,
            "project",
            "",
            "branch, tag, or full commit hash of base_repo",
        ),
        key(
            "stale_shadow",
            Both,
            "project",
            "refuse",
            "up with a stale shadow: refuse or warn",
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
            "seconds per container for down --now, 1 to 3600",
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
            "base_image",
            Both,
            "agent",
            "",
            "base image for building the agent (empty: the Dockerfile default)",
        ),
        key(
            "image",
            Both,
            "agent",
            "ghcr.io/bugrasan/sbx-agent:1",
            IMAGE,
        ),
        key(
            "image",
            Both,
            "proxy",
            "ghcr.io/bugrasan/sbx-proxy:2",
            IMAGE,
        ),
        key("build", Both, "agent", "", BUILD),
        key("build", Both, "proxy", "", BUILD),
        key("pull_policy", Both, "agent", "missing", PULL),
        key("pull_policy", Both, "proxy", "missing", PULL),
        key(
            "proxy_timeout",
            Both,
            "proxy",
            "60",
            "seconds up and start wait for a healthy proxy, 10 to 600",
        ),
    ]
};

impl Key {
    /// The default as `config keys` shows it
    pub fn default_text(&self) -> String {
        if self.name == "base_ref" {
            sys::release_tag(&VERSION)
        } else {
            self.default.into()
        }
    }

    /// The default as a value: empty for a required key, a path without ~
    pub fn default_value(&self) -> String {
        match self.default_text() {
            d if d == REQUIRED => String::new(),
            d if self.is_path() => sys::expand_home(&d),
            d => d,
        }
    }

    /// Keys whose value starts with ~ or ~/ for $HOME
    fn is_path(&self) -> bool {
        ["code_dir", "install_dir"].contains(&self.name)
    }

    /// Keys that hold a list; its value is one item per line
    pub fn is_list(&self) -> bool {
        self.name == "mounts"
    }

    /// The env name (S13.3); none for a key that belongs to one project. It
    /// carries the section for a key of several sections or a general name
    pub fn env_name(&self) -> Option<String> {
        let (name, sec) = (self.name.to_uppercase(), self.section.to_uppercase());
        match self.name {
            "name" | "mounts" => None,
            "image" => Some(crate::images::image_var(self.section)),
            "build" | "pull_policy" | "working_dir" => Some(format!("SBXCTR_{sec}_{name}")),
            _ => Some(format!("SBXCTR_{name}")),
        }
    }

    pub fn env_value(&self) -> Option<String> {
        let v = env(&self.env_name()?)?;
        Some(if self.is_path() {
            sys::expand_home(&v)
        } else {
            v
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
    /// The lists that are set to a value that is none: dropping one of them would
    /// change the containers without a word (WS-06)
    pub broken: Vec<String>,
    pub warnings: Vec<Warning>,
}

/// S13.1: the user cannot read the file; the hint of the error
pub struct Unreadable(pub String);

/// Reads config file `file`. toml_edit parses each statement on its own, so one
/// wrong line gives a warning and the other settings stay (AD-08); only a list
/// can take several lines
pub fn parse(file: &str, scope: Scope) -> Result<Parsed, Unreadable> {
    if !sys::is_file(file) {
        return Ok(Parsed::default());
    }
    let text = sys::read(file).map_err(|_| {
        Unreadable(format!(
            "make it readable for your user, for example 'chmod u+r {file}'"
        ))
    })?;
    let mut r = Reader {
        file,
        scope,
        out: Parsed::default(),
        section: Section::None,
    };
    let mut seen = Vec::new();
    // each kind is one warning at the place of its first (HN-08)
    let (mut bad_sections, mut bad_keys) = (Unknown::default(), Unknown::default());
    let lines: Vec<&str> = text.lines().collect();
    let mut i = 0;
    while i < lines.len() {
        let n = statement_lines(&lines[i..]);
        r.statement(
            i + 1,
            lines[i..i + n].join("\n").trim_start(),
            &mut seen,
            &mut bad_sections,
            &mut bad_keys,
        );
        i += n;
    }
    let run = crate::app::prog();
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

/// The number of lines of the statement that starts at the first line: more than
/// one for a list that ends on a later line. A list without an end is one line, so
/// that the lines below it still count
fn statement_lines(lines: &[&str]) -> usize {
    let first = lines[0].trim_start();
    let list = !first.starts_with(['#', '['])
        && first
            .split_once('=')
            .is_some_and(|(_, v)| v.trim_start().starts_with('['));
    if !list {
        return 1;
    }
    let ends = |n: &usize| lines[..*n].join("\n").parse::<DocumentMut>().is_ok();
    (1..=lines.len()).find(ends).unwrap_or(1)
}

enum Section {
    /// Before the first header
    None,
    Known(&'static str),
    /// The keys of an unknown section, or of [user] in a project file
    Skip,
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
    scope: Scope,
    out: Parsed,
    section: Section,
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

    fn statement(
        &mut self,
        n: usize,
        line: &str,
        seen: &mut Vec<&'static str>,
        bad_sections: &mut Unknown,
        bad_keys: &mut Unknown,
    ) {
        if line.is_empty() || line.starts_with('#') {
            return;
        }
        if line.starts_with('[') {
            let Some(sec) = header(line) else {
                // the header without a comment behind it
                let shown = re!(r"^\[[^\]#]*\]+")
                    .find(line)
                    .map_or(line.trim_end(), |m| m.as_str());
                bad_sections.add(self, n, shown.to_string());
                self.section = Section::Skip;
                return;
            };
            if self.scope == Scope::Project && sec == "user" {
                self.warn(
                    n,
                    "[user] is allowed in the user file only",
                    format!("move it to {}", user_file()),
                );
                self.section = Section::Skip;
                return;
            }
            if seen.contains(&sec) {
                self.warn(
                    n,
                    format!("section [{sec}] appears twice"),
                    "remove one of them",
                );
            }
            seen.push(sec);
            self.section = Section::Known(sec);
            return;
        }
        let Some((name, rest)) = line
            .split_once('=')
            .map(|(k, v)| (k.trim_end(), v))
            .filter(|(k, _)| !k.is_empty())
        else {
            self.warn(
                n,
                "expected 'key = value' or a section header",
                "correct the line, or put a # in front to make it a comment",
            );
            return;
        };
        let section = match self.section {
            Section::Skip => return,
            Section::Known(s) => Some(s),
            Section::None => None,
        };
        let run = crate::app::prog();
        if !re!("^[a-z][a-z0-9_]*$").is_match(name) {
            if name.contains(['.', '"', '\'']) {
                self.warn(
                    n,
                    "dotted or quoted keys are not supported",
                    "write the plain key below the header of its section",
                );
            } else {
                self.warn(
                    n,
                    format!("invalid key '{name}'"),
                    format!("see '{run} config keys' for the valid keys, or remove the line"),
                );
            }
            return;
        }
        let Some(section) = section else {
            self.warn(
                n,
                format!("key '{name}' before the first section header"),
                format!("move it below the header of its section; see '{run} config keys'"),
            );
            return;
        };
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
        if self.out.values.contains_key(&id) {
            self.warn(
                n,
                format!("duplicate key '{name}' in [{section}]; the first value stays"),
                "remove one of them",
            );
            return;
        }
        match value(rest, key.is_list()) {
            Err((text, hint)) => {
                if key.is_list() {
                    self.out.broken.push(id);
                }
                self.warn(n, text, hint);
            }
            Ok(v) => {
                let v = if key.is_path() {
                    sys::expand_home(&v)
                } else {
                    v
                };
                self.out.values.insert(id, v);
            }
        }
    }
}

fn user_file() -> String {
    sys::real(&user_config_path())
}

/// The known section that header line `line` names
fn header(line: &str) -> Option<&'static str> {
    let doc: DocumentMut = line.parse().ok()?;
    let (name, item) = doc.iter().next()?;
    // [a.b] has a subtable, and [[a]] is an array
    item.as_table().filter(|t| t.is_empty())?;
    SECTIONS.into_iter().find(|s| *s == name)
}

/// The value from the text after '=', or the problem with its hint. A list
/// becomes one item per line
fn value(text: &str, list: bool) -> Result<String, (&'static str, &'static str)> {
    let t = text.trim_start();
    if list != t.starts_with('[') && !t.is_empty() && !t.starts_with('#') {
        return Err(match list {
            true => (
                "value must be a list",
                "write the items in double quotes between [ and ], separated by commas",
            ),
            false => (
                "value must not be a list",
                "write one value in double quotes",
            ),
        });
    }
    if t.starts_with("\"\"\"") || t.starts_with("'''") {
        return Err((
            "multiline strings are not supported",
            "write the value in one line, in double quotes",
        ));
    }
    if t.starts_with('{') {
        return Err((
            "inline tables are not supported",
            "write each key on its own line below a section header",
        ));
    }
    let doc = format!("v = {t}").parse::<DocumentMut>();
    match doc
        .as_ref()
        .ok()
        .and_then(|d| d.get("v"))
        .and_then(Item::as_value)
    {
        Some(Value::Array(a)) => {
            let items: Option<Vec<&str>> = a.iter().map(Value::as_str).collect();
            match items {
                Some(v) if !v.iter().any(|s| s.contains('\n')) => Ok(v.join("\n")),
                _ => Err((
                    "the items of the list must be strings of one line",
                    "put each item in double quotes",
                )),
            }
        }
        _ if list && t.starts_with('[') => Err((
            "the list is not valid",
            "put each item in double quotes, separate them by commas, and end the list with ]",
        )),
        Some(Value::String(s)) => Ok(s.value().clone()),
        Some(Value::Integer(i)) => Ok(i.value().to_string()),
        Some(Value::Boolean(b)) => Ok(b.value().to_string()),
        _ => Err(string_problem(t)),
    }
}

/// Says what is wrong with a value that toml_edit refuses or that is no string,
/// whole number, or boolean
fn string_problem(t: &str) -> (&'static str, &'static str) {
    let Some(quote) = t.chars().next().filter(|c| "'\"".contains(*c)) else {
        return match t.is_empty() || t.starts_with('#') {
            true => ("missing value", "add a value, or remove the line"),
            false => ("value must be quoted", "put the value in double quotes"),
        };
    };
    let whole = if quote == '"' {
        re!(r#"^"(?:[^"\\]|\\.)*""#)
    } else {
        re!("^'[^']*'")
    };
    match whole.find(t) {
        None => ("unterminated string", "add the closing quote"),
        Some(m) if !re!(r"^\s*(#.*)?$").is_match(&t[m.end()..]) => (
            "unexpected text after the string",
            "remove the text behind the closing quote, or start it with #",
        ),
        Some(_) => (
            "invalid escape in string",
            r"use \\ for a backslash, or put the value in single quotes",
        ),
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
                        _ => k.default_text(),
                    };
                    out += &format!("#{} = \"{def}\"\n", k.name);
                }
            }
        }
    }
    out
}

pub fn user_template() -> String {
    "# sbxctr config file (user); parsed, never sourced; TOML subset (see INSTRUCTIONS.md)\n\
     # Precedence: command-line option > environment variable SBXCTR_<KEY> > project sbxctr.toml > this file > default\n"
        .to_string()
        + &body(Scope::User, &Values::new())
}

/// The project file with `values` as active lines
pub fn project_template(values: &Values) -> String {
    "# sbxctr project root marker and project config; parsed, never sourced; TOML subset (see INSTRUCTIONS.md)\n\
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

    #[test]
    fn values_of_the_subset() {
        assert_eq!(value(r#" "a\"b\\c" # x"#, false), Ok(r#"a"b\c"#.into()));
        assert_eq!(value(" 'C:\\x'", false), Ok("C:\\x".into()));
        assert_eq!(value(" 42", false), Ok("42".into()));
        assert_eq!(value("true", false), Ok("true".into()));
        for (text, problem) in [
            ("podman", "value must be quoted"),
            ("1.5", "value must be quoted"),
            ("", "missing value"),
            ("# x", "missing value"),
            ("\"a", "unterminated string"),
            ("'a' b", "unexpected text after the string"),
            (r#""a\q""#, "invalid escape in string"),
            ("[1]", "value must not be a list"),
            ("{a=1}", "inline tables are not supported"),
        ] {
            assert_eq!(value(text, false).unwrap_err().0, problem, "{text}");
        }
    }

    #[test]
    fn a_list_can_take_several_lines() {
        let p = parsed(
            "[agent]\nmounts = [\n  \"a:b\", # x\n  'c',\n]\ngit_author = \"host\"\n",
            Scope::Project,
        );
        assert!(p.warnings.is_empty());
        assert_eq!(p.values["agent.mounts"], "a:b\nc");
        assert_eq!(p.values["agent.git_author"], "host");
        for (text, problem) in [
            ("mounts = \"a\"", "value must be a list"),
            (
                "mounts = [1]",
                "the items of the list must be strings of one line",
            ),
            ("mounts = [\"a\"", "the list is not valid"),
            ("mounts =", "missing value"),
        ] {
            // the settings below a wrong list stay
            let p = parsed(
                &format!("[agent]\n{text}\ngit_author = \"host\"\n"),
                Scope::Project,
            );
            assert_eq!(p.warnings[0].text, problem, "{text}");
            assert_eq!(p.values["agent.git_author"], "host");
            assert_eq!(p.broken, ["agent.mounts"]);
        }
    }

    #[test]
    fn a_wrong_line_keeps_the_other_settings() {
        let p = parsed(
            "[project]\nname = demo\nruntime = \"docker\"\nruntime = \"x\"\n[nope]\na = 1\n",
            Scope::Project,
        );
        assert_eq!(p.values.get("project.runtime").unwrap(), "docker");
        let texts: Vec<&str> = p.warnings.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(
            texts,
            [
                "value must be quoted",
                "duplicate key 'runtime' in [project]; the first value stays",
                "unknown section [nope]; skipping its keys"
            ]
        );
        assert!(p.warnings[2].place.ends_with(":5"));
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
