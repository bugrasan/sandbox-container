//! The definitions of credentials (AD-102): files that say which hosts get which
//! header from the proxy, what the agent sees instead of the secret, and what must
//! run there. They hold no secret, so they can be shared; the secrets are in the age
//! file (src/credentials.rs). A link in the folder of the enabled ones switches a
//! definition on, as in sites-enabled of Apache. An enabled file also opens its hosts,
//! and a file with [allow] does only that, without a login (AD-104)

use std::collections::BTreeMap;
use std::os::unix::fs::PermissionsExt;

use serde::Deserialize;

use crate::app::prog;
use crate::hosts;
use crate::proxy::agent_can_write;
use crate::sys::{self, quoted, re};
use crate::ui::Message;

/// The version of the file format that this program reads
const FORMAT: i64 = 1;

/// The headers that proxy-credential of the proxy image can set
const HEADERS: [&str; 2] = ["Authorization", "X-Api-Key"];

/// The content of a file
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Content {
    #[serde(rename = "format")]
    _format: u32,
    /// The user name for {basic} when the age file has none
    user: Option<String>,
    /// Whether the file with the name of the definition runs in the agent
    #[serde(default)]
    provision: bool,
    #[serde(default)]
    env: BTreeMap<String, String>,
    inject: Option<Inject>,
    allow: Option<Allow>,
}

/// The hosts that are open without a login
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Allow {
    hosts: Vec<String>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Inject {
    pub hosts: Vec<String>,
    pub header: String,
    /// The value of the header, with {secret} or {basic}
    pub format: String,
}

/// The format alone: a newer file can have parts that this program does not know
#[derive(Deserialize)]
struct Head {
    format: Option<serde_json::Value>,
}

#[derive(Clone, Debug)]
pub struct Definition {
    pub name: String,
    pub user: Option<String>,
    /// The variables of the agent with their dummy values
    pub env: Vec<(String, String)>,
    pub inject: Inject,
    /// A script or a program for the agent
    pub script: Option<Vec<u8>>,
}

/// A file of the user: one with a login, or one that only opens hosts
#[derive(Clone, Debug)]
pub enum File {
    Login(Definition),
    Open(Vec<String>),
}

impl File {
    pub fn hosts(&self) -> &[String] {
        match self {
            File::Login(d) => &d.inject.hosts,
            File::Open(hosts) => hosts,
        }
    }

    pub fn login(self) -> Option<Definition> {
        match self {
            File::Login(d) => Some(d),
            File::Open(_) => None,
        }
    }
}

impl Definition {
    /// Whether the credential needs a user
    pub fn is_basic(&self) -> bool {
        self.inject.format.contains("{basic}")
    }
}

/// The folder with all definitions of the user. No agent can mount it, as up refuses
/// mounts that lead to the folder of the user config (LY-05)
pub fn available() -> String {
    format!(
        "{}/credentials.available",
        sys::parent(&crate::config::user_config_path())
    )
}

fn file(folder: &str, name: &str) -> String {
    format!("{folder}/{name}.toml")
}

/// The names of the definitions in a folder; other files do not count
pub fn names(folder: &str) -> Vec<String> {
    let all = sys::names(folder).into_iter();
    all.filter_map(|f| f.strip_suffix(".toml").map(str::to_string))
        .filter(|n| !n.is_empty() && !n.starts_with('.'))
        .collect()
}

/// Whether a text has the form of a name
pub fn is_name(name: &str) -> bool {
    re!("^[a-z0-9][a-z0-9_-]{0,30}$").is_match(name)
}

/// Whether `folder` has the definition, also as a link that leads to nothing
pub fn has(folder: &str, name: &str) -> bool {
    sys::exists(file(folder, name))
}

/// Reads the definition `name` of a folder. A file that an agent can write is
/// refused before it is read: `root` is the project, if any
pub fn load(root: &str, folder: &str, name: &str) -> Result<File, Message> {
    let path = file(folder, name);
    if !is_name(name) {
        return Err((
            format!("the name {} is not valid", quoted(name)),
            format!("rename {path}; {}", crate::app::NAME_HINT),
        ));
    }
    let safe = |path: &str| match agent_can_write(root, path) {
        true => Err((
            format!("{path} is writable by the agent"),
            "move the file out of mnt-workspaces/ and mnt-home/, also where a link leads"
                .to_string(),
        )),
        false => Ok(()),
    };
    safe(&path)?;
    if !sys::resolves(&path) {
        return Err(match sys::is_link(&path) {
            true => (
                format!("{path} is a link that leads to nothing"),
                format!(
                    "run '{} cred disable {name}', or bring its file back",
                    prog()
                ),
            ),
            false => (
                format!("there is no credential file {path}"),
                format!("run '{} cred list' to see all files", prog()),
            ),
        });
    }
    let text = sys::read(&path).map_err(|e| (e.to_string(), "make it readable".to_string()))?;
    parse(name, &path, &text, || {
        // next to the file itself, not next to a link to it
        let real = sys::real(&path);
        let script = real.strip_suffix(".toml").unwrap_or(&real);
        safe(script)?;
        read_script(script)
    })
}

/// The script is for the agent only: without the mode of a program, nobody starts it
/// on the host by accident
fn read_script(path: &str) -> Result<Vec<u8>, Message> {
    let problem = |why: &str, hint: String| Err((format!("the script {path} {why}"), hint));
    if !sys::is_file(path) {
        return problem(
            "is not a file",
            "create it, or remove 'provision = true' from the credential file".into(),
        );
    }
    let mode = std::fs::metadata(path).map_or(0, |m| m.permissions().mode());
    if mode & 0o111 != 0 {
        return problem(
            "is executable, but it must run in the agent only",
            format!("run 'chmod a-x {}'", sys::sh_word(path)),
        );
    }
    std::fs::read(path).or_else(|_| problem("is not readable", "make it readable".into()))
}

/// The checked hosts of a list, each once
fn each(
    list: &[String],
    check: fn(&str) -> Result<String, Message>,
) -> Result<Vec<String>, Message> {
    let mut hosts: Vec<String> = Vec::new();
    for h in list {
        let h = check(h)?;
        if !hosts.contains(&h) {
            hosts.push(h);
        }
    }
    match hosts.is_empty() {
        true => Err(("hosts is empty".into(), "name at least one host".into())),
        false => Ok(hosts),
    }
}

/// Reads the text of definition `name`; `place` is its file for messages
pub fn parse(
    name: &str,
    place: &str,
    text: &str,
    script: impl FnOnce() -> Result<Vec<u8>, Message>,
) -> Result<File, Message> {
    let toml_error = |e: toml_edit::de::Error| {
        let line = sys::line_at(text, e.span().map_or(0, |s| s.start));
        let why: Vec<&str> = e.message().lines().collect();
        (
            format!("{place}:{line}: {}", why.join(", ")),
            "correct this line; see 'Credential files' in INSTRUCTIONS.md".to_string(),
        )
    };
    let bad = |why: String, hint: &str| Err((format!("{place}: {why}"), hint.to_string()));
    let head: Head = toml_edit::de::from_str(text).map_err(toml_error)?;
    match head.format.and_then(|f| f.as_i64()) {
        Some(n) if n == FORMAT => {}
        Some(n) if n > FORMAT => {
            return bad(
                format!("format {n} is newer than this program"),
                "install a newer version of sbxctr",
            );
        }
        _ => {
            return bad(
                "format is missing or not valid".into(),
                "add format = 1 as first line",
            );
        }
    }
    let c: Content = toml_edit::de::from_str(text).map_err(toml_error)?;
    let named = |(why, hint): Message| (format!("{place}: {why}"), hint);
    let mut inject = match (c.inject, c.allow) {
        (Some(inject), None) => inject,
        (None, Some(allow)) => {
            if c.user.is_some() || c.provision || !c.env.is_empty() {
                return bad(
                    "user, provision, and [env] need a login".into(),
                    "a file with [allow] has only hosts; remove the rest",
                );
            }
            let hosts = each(&allow.hosts, hosts::host).map_err(named)?;
            return Ok(File::Open(hosts));
        }
        // without this error, a login that lost its section would open hosts
        _ => {
            return bad(
                "needs either [inject] or [allow]".into(),
                "write [inject] for hosts with a login, or [allow] for hosts without one",
            );
        }
    };
    inject.hosts = each(&inject.hosts, hosts::exact).map_err(named)?;
    if !HEADERS.contains(&inject.header.as_str()) {
        return bad(
            format!("header {} is not possible", quoted(&inject.header)),
            "use Authorization or X-Api-Key",
        );
    }
    let rest = inject.format.replace("{secret}", "").replace("{basic}", "");
    if rest == inject.format || rest.contains(['{', '}']) || !is_value(&rest) {
        return bad(
            format!("format {} is not valid", quoted(&inject.format)),
            "write the value of the header with {secret} or {basic}, such as \"Bearer {secret}\"",
        );
    }
    for (k, v) in &c.env {
        if !re!("^[A-Za-z_][A-Za-z0-9_]*$").is_match(k) || v.chars().any(char::is_control) {
            return bad(
                format!("the variable {} in [env] is not valid", quoted(k)),
                "use letters, digits, and _ in the name, and a value of one line",
            );
        }
    }
    if c.user.as_deref().is_some_and(|u| !is_user(u)) {
        return bad("user is not valid".into(), USER_HINT);
    }
    Ok(File::Login(Definition {
        name: name.into(),
        user: c.user,
        env: c.env.into_iter().collect(),
        inject,
        script: c.provision.then(script).transpose()?,
    }))
}

/// Whether proxy-credential takes this text as a part of a header
pub fn is_value(s: &str) -> bool {
    s.chars()
        .all(|c| matches!(c, ' '..='~') && c != '"' && c != '\\')
}

pub const USER_HINT: &str =
    "a user name has no ':', no blank at its ends, and no control character";

pub fn is_user(u: &str) -> bool {
    !u.is_empty() && u.trim() == u && !u.contains(|c: char| c == ':' || c.is_control())
}

/// The problems that definitions have together: each host and each variable belongs to
/// one of them, and no variable replaces one of `reserved`, which sbxctr sets
pub fn conflicts(all: &[Definition], reserved: &[String]) -> Vec<Message> {
    let mut out = Vec::new();
    let (mut hosts, mut vars) = (BTreeMap::new(), BTreeMap::new());
    let disable = |a: &str, b: &str| {
        let run = prog();
        format!("run '{run} cred disable {a}' or '{run} cred disable {b}'")
    };
    for d in all {
        for h in &d.inject.hosts {
            if let Some(other) = hosts.insert(h, &d.name) {
                out.push((
                    format!("the credentials {other} and {} both name {h}", d.name),
                    disable(other, &d.name),
                ));
            }
        }
        for (k, _) in &d.env {
            if reserved.contains(k) {
                out.push((
                    format!("the credential {} sets the variable {k} of sbxctr", d.name),
                    "remove it from [env] of its file".into(),
                ));
            } else if let Some(other) = vars.insert(k, &d.name) {
                out.push((
                    format!("the credentials {other} and {} both set {k}", d.name),
                    disable(other, &d.name),
                ));
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const GOOD: &str = "format = 1\nuser = \"me\"\n[env]\nA_TOKEN = \"x\"\n[inject]\nhosts = [\"A.example.org\", \"b.example.org\"]\nheader = \"Authorization\"\nformat = \"Basic {basic}\"\n";

    fn file(text: &str) -> Result<File, Message> {
        parse("s", "/s.toml", text, || Ok(b"script".to_vec()))
    }

    fn read(text: &str) -> Result<Definition, Message> {
        file(text).map(|f| f.login().unwrap())
    }

    #[test]
    fn the_files_of_the_repository_are_valid() {
        let folder = concat!(env!("CARGO_MANIFEST_DIR"), "/credentials");
        let contrib = format!("{folder}-contrib");
        assert!(names(folder).len() > 4);
        for (folder, max) in [(folder, 31), (&contrib, 23)] {
            for n in names(folder) {
                let d = load("/nowhere", folder, &n).unwrap().login();
                assert_eq!(d.is_none(), n.ends_with("-no-cred"), "{n}");
                assert!(n.len() <= max, "{n}");
                assert!(max < 31 || !n.ends_with("-contrib"), "{n}");
            }
        }
    }

    #[test]
    fn a_file_without_a_login_has_only_hosts() {
        let text = "format = 1\n[allow]\nhosts = [\"A.org\", \".b.org\", \"a.org\"]\n";
        let f = file(text).unwrap();
        assert_eq!(f.hosts(), ["a.org", ".b.org"]);
        assert!(f.login().is_none());
        let only = "/s.toml: user, provision, and [env] need a login";
        let either = "/s.toml: needs either [inject] or [allow]";
        for (from, to, want) in [
            ("[allow]", "user = \"me\"\n[allow]", only),
            ("[allow]", "provision = true\n[allow]", only),
            ("[allow]", "[env]\nA = \"b\"\n[allow]", only),
            (text, GOOD, ""),
            (text, &format!("{GOOD}[allow]\nhosts = [\"a.org\"]"), either),
            (text, "format = 1", either),
            (
                "[\"A.org\", \".b.org\", \"a.org\"]",
                "[]",
                "/s.toml: hosts is empty",
            ),
            (
                "A.org",
                "https://a.org",
                "/s.toml: host 'https://a.org' is a URL",
            ),
            (
                "hosts",
                "header = \"X\"\nhosts",
                "/s.toml:3: unknown field `header`",
            ),
        ] {
            assert!(text.contains(from), "{from}");
            match file(&text.replacen(from, to, 1)) {
                Ok(_) => assert!(want.is_empty(), "{to}"),
                Err((msg, _)) => assert!(!want.is_empty() && msg.starts_with(want), "{msg}"),
            }
        }
    }

    #[test]
    fn a_definition_is_read() {
        let d = read(GOOD).unwrap();
        assert_eq!(d.user.as_deref(), Some("me"));
        assert_eq!(d.env, [("A_TOKEN".into(), "x".into())]);
        assert_eq!(d.inject.hosts, ["a.example.org", "b.example.org"]);
        assert!(d.is_basic() && d.script.is_none());
        let small = "format = 1\n[inject]\nhosts = [\"a.org\"]\nheader = \"X-Api-Key\"\nformat = \"{secret}\"";
        assert!(read(small).unwrap().env.is_empty());
    }

    #[test]
    fn a_wrong_definition_names_its_place() {
        for (from, to, want) in [
            ("user", "usr", "/s.toml:2: unknown field `usr`"),
            ("[env]", "[env", "/s.toml:3: "),
            ("format = \"B", "#", "/s.toml:5: missing field `format`"),
            ("[inject]", "[[inject]]", "/s.toml:5: "),
            ("[inject]", "[allow]", "/s.toml:7: unknown field `header`"),
            (
                "[inject]",
                "[injects]",
                "/s.toml:5: unknown field `injects`",
            ),
            (
                "[\"A.example.org\", \"b.example.org\"]",
                "\"a.org\"",
                "/s.toml:6: ",
            ),
            (
                "[\"A.example.org\", \"b.example.org\"]",
                "[]",
                "/s.toml: hosts is empty",
            ),
            (
                "A.example.org",
                ".example.org",
                "/s.toml: host '.example.org' has a leading dot",
            ),
            (
                "A.example.org",
                "https://a.org",
                "/s.toml: host 'https://a.org' is a URL",
            ),
            (
                "\"Authorization\"",
                "\"Cookie\"",
                "/s.toml: header 'Cookie' is not possible",
            ),
            ("{basic}", "x", "/s.toml: format 'Basic x' is not valid"),
            ("{basic}", "{basic} {x}", "/s.toml: format "),
            ("{basic}", "{basic}\\n", "/s.toml: format "),
            ("{basic}", "{basic}\\\"", "/s.toml: format "),
            ("A_TOKEN", "\"A=B\"", "/s.toml: the variable 'A=B' in [env]"),
            ("\"me\"", "\"m:e\"", "/s.toml: user is not valid"),
            (
                "format = 1\n",
                "",
                "/s.toml: format is missing or not valid",
            ),
            (
                "format = 1",
                "format = \"1\"",
                "/s.toml: format is missing or not valid",
            ),
            // also when the rest of the file is not known here
            (
                "format = 1\nuser",
                "format = 2\nnew",
                "/s.toml: format 2 is newer than this program",
            ),
        ] {
            assert!(GOOD.contains(from), "{from}");
            let (msg, hint) = read(&GOOD.replacen(from, to, 1)).unwrap_err();
            assert!(msg.starts_with(want), "{msg}");
            assert!(!hint.is_empty());
        }
    }

    #[test]
    fn definitions_share_no_host_and_no_variable() {
        let a = read(GOOD).unwrap();
        let mut b = Definition {
            name: "b".into(),
            ..a.clone()
        };
        b.inject.hosts = vec!["b.example.org".into()];
        assert!(conflicts(std::slice::from_ref(&a), &["HOME".into()]).is_empty());
        let all: Vec<String> = conflicts(&[a.clone(), b], &[])
            .into_iter()
            .map(|m| m.0)
            .collect();
        assert_eq!(
            all,
            [
                "the credentials s and b both name b.example.org",
                "the credentials s and b both set A_TOKEN"
            ]
        );
        let p = conflicts(&[a], &["A_TOKEN".into()]);
        assert_eq!(
            p[0].0,
            "the credential s sets the variable A_TOKEN of sbxctr"
        );
    }
}
