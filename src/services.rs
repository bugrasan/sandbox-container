//! The services that get a login of the user from the proxy (AD-102): what
//! `[tokens] use` names. A definition says which hosts get which header, what the
//! agent sees instead of the token, and what must run there. It holds no secret,
//! so it can be shared; the token is in the age file (src/tokens.rs)

use std::collections::BTreeMap;
use std::os::unix::fs::PermissionsExt;

use serde::Deserialize;

use crate::hosts;
use crate::proxy::agent_can_write;
use crate::sys::{self, quoted, re};
use crate::ui::Message;

/// The definitions of sbxctr: name, text, and tool
const BUILT_IN: &[(&str, &str, &str)] = &[(
    "claude",
    include_str!("services/claude.toml"),
    include_str!("services/claude"),
)];

/// The headers that proxy-token of the proxy image can set
const HEADERS: [&str; 2] = ["Authorization", "X-Api-Key"];

/// The content of a definition file
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Definition {
    /// The user name for {basic} when the age file has none
    user: Option<String>,
    /// Whether the file with the name of the service runs in the agent
    #[serde(default)]
    tool: bool,
    #[serde(default)]
    env: BTreeMap<String, String>,
    #[serde(default)]
    inject: Vec<Inject>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Inject {
    pub host: String,
    pub header: String,
    /// The value of the header, with {token} or {basic}
    pub format: String,
}

impl Inject {
    /// Whether the header needs a user name
    pub fn is_basic(&self) -> bool {
        self.format.contains("{basic}")
    }
}

#[derive(Clone, Debug)]
pub struct Service {
    pub name: String,
    /// The definition file; none for one of sbxctr
    pub file: Option<String>,
    pub user: Option<String>,
    /// The variables of the agent with their dummy values
    pub env: Vec<(String, String)>,
    pub inject: Vec<Inject>,
    /// A script or a program for the agent
    pub tool: Option<Vec<u8>>,
}

impl Service {
    pub fn is_basic(&self) -> bool {
        self.inject.iter().any(Inject::is_basic)
    }
}

/// The folder of the user's own definitions. No agent can mount it, as up refuses
/// mounts that lead to the folder of the user config (LY-05)
pub fn dir() -> String {
    format!(
        "{}/services",
        sys::parent(&crate::config::user_config_path())
    )
}

/// The names of all services, for a hint
fn names() -> Vec<String> {
    let mut all: Vec<String> = BUILT_IN.iter().map(|(n, _, _)| n.to_string()).collect();
    let own = sys::names(&dir()).into_iter();
    all.extend(own.filter_map(|f| f.strip_suffix(".toml").map(str::to_string)));
    all.sort();
    all.dedup();
    all
}

/// The service `name`: the user's own definition wins over one of sbxctr. A file that
/// an agent can write is refused before it is read: `root` is the project, if any
pub fn find(root: &str, name: &str) -> Result<Service, Message> {
    let unknown = || {
        (
            format!("unknown service {}", quoted(name)),
            format!(
                "use {}, or define it in {}/<name>.toml",
                names().join(", "),
                dir()
            ),
        )
    };
    if !re!("^[a-z0-9][a-z0-9_-]{0,30}$").is_match(name) {
        return Err(unknown());
    }
    let base = format!("{}/{name}", dir());
    let file = format!("{base}.toml");
    if !sys::exists(&file) {
        let (_, text, tool) = BUILT_IN
            .iter()
            .find(|(n, _, _)| *n == name)
            .ok_or_else(unknown)?;
        return parse(
            name,
            "the definition of sbxctr",
            text,
            || Ok((*tool).into()),
        )
        .map(|s| Service { file: None, ..s });
    }
    let safe = |path: &str| match agent_can_write(root, path) {
        true => Err((
            format!("{path} is writable by the agent"),
            "move the file out of mnt-workspaces/ and mnt-home/, also where a link leads"
                .to_string(),
        )),
        false => Ok(()),
    };
    safe(&file)?;
    let text = sys::read(&file).map_err(|e| (e.to_string(), "make it readable".to_string()))?;
    parse(name, &file, &text, || {
        safe(&base)?;
        own_tool(&base)
    })
}

/// The tool of an own definition. It is for the agent only: without the mode of a
/// program, nobody starts it on the host by accident
fn own_tool(path: &str) -> Result<Vec<u8>, Message> {
    let problem = |why: &str, hint: String| Err((format!("the tool {path} {why}"), hint));
    if !sys::is_file(path) {
        return problem(
            "is not a file",
            "create it, or remove 'tool = true' from the definition".into(),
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

/// Reads the definition of service `name`; `place` is its file for messages
fn parse(
    name: &str,
    place: &str,
    text: &str,
    tool: impl FnOnce() -> Result<Vec<u8>, Message>,
) -> Result<Service, Message> {
    let d: Definition = toml_edit::de::from_str(text).map_err(|e| {
        let line = sys::line_at(text, e.span().map_or(0, |s| s.start));
        let why: Vec<&str> = e.message().lines().collect();
        (
            format!("{place}:{line}: {}", why.join(", ")),
            "correct this line; see 'Own services' in INSTRUCTIONS.md".into(),
        )
    })?;
    let bad = |why: String, hint: &str| Err((format!("{place}: {why}"), hint.to_string()));
    if d.inject.is_empty() {
        return bad(
            "no [[inject]] section".into(),
            "add one with host, header, and format for each host",
        );
    }
    let mut inject: Vec<Inject> = Vec::new();
    for i in d.inject {
        let host = match hosts::exact(&i.host) {
            Ok(h) => h,
            Err((msg, hint)) => return bad(msg, &hint),
        };
        if inject.iter().any(|o| o.host == host) {
            return bad(
                format!("host {} is there twice", quoted(&host)),
                "a host gets one header; remove one of them",
            );
        }
        if !HEADERS.contains(&i.header.as_str()) {
            return bad(
                format!("header {} is not possible", quoted(&i.header)),
                "use Authorization or X-Api-Key",
            );
        }
        let rest = i.format.replace("{token}", "").replace("{basic}", "");
        if rest == i.format || rest.contains(['{', '}']) || !is_value(&rest) {
            return bad(
                format!("format {} is not valid", quoted(&i.format)),
                "write the value of the header with {token} or {basic}, such as \"Bearer {token}\"",
            );
        }
        inject.push(Inject { host, ..i });
    }
    for (k, v) in &d.env {
        if !re!("^[A-Za-z_][A-Za-z0-9_]*$").is_match(k) || v.chars().any(char::is_control) {
            return bad(
                format!("the variable {} in [env] is not valid", quoted(k)),
                "use letters, digits, and _ in the name, and a value of one line",
            );
        }
    }
    if d.user.as_deref().is_some_and(|u| !is_user(u)) {
        return bad("user is not valid".into(), USER_HINT);
    }
    Ok(Service {
        name: name.into(),
        file: Some(place.into()),
        user: d.user,
        env: d.env.into_iter().collect(),
        inject,
        tool: d.tool.then(tool).transpose()?,
    })
}

/// Whether proxy-token takes this text as a part of a header
pub fn is_value(s: &str) -> bool {
    s.chars()
        .all(|c| matches!(c, ' '..='~') && c != '"' && c != '\\')
}

pub const USER_HINT: &str =
    "a user name has no ':', no blank at its ends, and no control character";

pub fn is_user(u: &str) -> bool {
    !u.is_empty() && u.trim() == u && !u.contains(|c: char| c == ':' || c.is_control())
}

/// The problems that services have together: each host and each variable belongs to
/// one of them, and no variable replaces one of `reserved`, which sbxctr sets
pub fn conflicts(all: &[Service], reserved: &[String]) -> Vec<Message> {
    let mut out = Vec::new();
    let (mut hosts, mut vars) = (BTreeMap::new(), BTreeMap::new());
    for s in all {
        for i in &s.inject {
            if let Some(other) = hosts.insert(&i.host, &s.name) {
                out.push((
                    format!("the services {other} and {} both name {}", s.name, i.host),
                    "a host gets one login; remove one of them from [tokens] use".into(),
                ));
            }
        }
        for (k, _) in &s.env {
            if reserved.contains(k) {
                out.push((
                    format!("the service {} sets the variable {k} of sbxctr", s.name),
                    "remove it from [env] of the definition".into(),
                ));
            } else if let Some(other) = vars.insert(k, &s.name) {
                out.push((
                    format!("the services {other} and {} both set {k}", s.name),
                    "remove one of them from [tokens] use".into(),
                ));
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const GOOD: &str = "user = \"me\"\n[env]\nA_TOKEN = \"x\"\n[[inject]]\nhost = \"A.example.org\"\nheader = \"Authorization\"\nformat = \"Basic {basic}\"\n";

    fn read(text: &str) -> Result<Service, Message> {
        parse("s", "/s.toml", text, || Ok(b"tool".to_vec()))
    }

    #[test]
    fn the_definitions_of_sbxctr_are_valid() {
        for (name, text, tool) in BUILT_IN {
            let s = parse(name, "x", text, || Ok((*tool).into())).unwrap();
            assert!(s.tool.unwrap().starts_with(b"#!/bin/sh\n"));
        }
    }

    #[test]
    fn a_definition_is_read() {
        let s = read(GOOD).unwrap();
        assert_eq!(s.user.as_deref(), Some("me"));
        assert_eq!(s.env, [("A_TOKEN".into(), "x".into())]);
        assert_eq!(s.inject[0].host, "a.example.org");
        assert!(s.is_basic() && s.tool.is_none());
        assert!(
            read(&format!("tool = true\n{GOOD}"))
                .unwrap()
                .tool
                .is_some()
        );
    }

    #[test]
    fn a_wrong_definition_names_its_place() {
        for (from, to, want) in [
            ("user", "usr", "/s.toml:1: unknown field `usr`"),
            ("[env]", "[env", "/s.toml:2: "),
            ("format = ", "#", "/s.toml:4: missing field `format`"),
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
                "[[inject]]",
                "[[injects]]",
                "/s.toml:4: unknown field `injects`",
            ),
        ] {
            assert!(GOOD.contains(from), "{from}");
            let (msg, hint) = read(&GOOD.replacen(from, to, 1)).unwrap_err();
            assert!(msg.starts_with(want), "{msg}");
            assert!(!hint.is_empty());
        }
        let twice = GOOD.to_string() + &GOOD[GOOD.find("[[").unwrap()..];
        assert_eq!(
            read(&twice).unwrap_err().0,
            "/s.toml: host 'a.example.org' is there twice"
        );
        assert_eq!(read("").unwrap_err().0, "/s.toml: no [[inject]] section");
    }

    #[test]
    fn services_share_no_host_and_no_variable() {
        let a = read(GOOD).unwrap();
        let b = Service {
            name: "b".into(),
            ..a.clone()
        };
        assert!(conflicts(std::slice::from_ref(&a), &["HOME".into()]).is_empty());
        let all: Vec<String> = conflicts(&[a.clone(), b], &[])
            .into_iter()
            .map(|m| m.0)
            .collect();
        assert_eq!(
            all,
            [
                "the services s and b both name a.example.org",
                "the services s and b both set A_TOKEN"
            ]
        );
        let p = conflicts(&[a], &["A_TOKEN".into()]);
        assert_eq!(p[0].0, "the service s sets the variable A_TOKEN of sbxctr");
    }
}
