//! The logins of the user for the proxy (AD-102): from the age file on the host,
//! through a pipe, into a volume in memory that only the proxy mounts. No token is
//! in a message, an argument, a variable, or a plain file

use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;

use base64ct::{Base64, Encoding};
use serde::Deserialize;

use crate::age;
use crate::app::{App, prog};
use crate::cli::TokensArgs;
use crate::container::{PROJECT, PROXY, agent_env, podman, podman_out};
use crate::error::{IoContext, Result, fail, fail_hint, usage, usage_hint};
use crate::proxy::agent_can_write;
use crate::services::{self, Service, is_user, is_value};
use crate::sys;

/// Where the proxy reads the tokens
pub const TARGET: &str = "/run/tokens";
/// The file for proxy-token, and the one that says where it comes from
const TOKENS: &str = "tokens";
const SOURCE: &str = "source";
/// The user of the proxy, in the container and in the archive
const PROXY_UID: u64 = 13;
/// Without uid and gid, the proxy cannot open the volume after a stop and a start:
/// Podman gives it to the user of the container only the first time
const VOLUME_OPTIONS: &str = "size=1m,mode=0700,uid=13,gid=13";

/// The settings of [tokens]; without a service, there is nothing to do
#[derive(Default)]
pub struct Tokens {
    pub services: Vec<Service>,
    file: String,
    identity: Option<String>,
}

/// The archive for the proxy and its source; none when the proxy has the tokens
pub type Prepared = Option<(Vec<u8>, String)>;

/// What the age file says about a service
#[derive(Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct Login {
    user: Option<String>,
    token: String,
}

type Logins = BTreeMap<String, Login>;

/// Reads the decrypted text of `file`. The message has only the line: the reason of
/// the TOML library can quote a token
fn parse(file: &str, text: &str) -> Result<Logins> {
    toml_edit::de::from_str(text).map_err(|e| {
        let line = sys::line_at(text, e.span().map_or(0, |s| s.start));
        fail_hint(
            format!("line {line} of the decrypted {file} is not valid"),
            "each service has a section such as [claude] with token = \"...\", and user = \"...\" where it needs one",
        )
    })
}

fn is_token(t: &str) -> bool {
    !t.is_empty() && !t.contains(|c: char| c.is_whitespace() || c.is_control())
}

/// The lines for proxy-token (AD-95): one per host with its whole header
fn lines(services: &[Service], logins: &Logins, file: &str) -> Result<String> {
    let mut out = String::new();
    for s in services {
        let again = format!("run '{} config tokens {}'", prog(), s.name);
        let bad = |why: &str| Err(fail_hint(format!("{why} in {file}"), again.as_str()));
        let Some(login) = logins.get(&s.name) else {
            return bad(&format!("there is no token for {}", s.name));
        };
        if !is_token(&login.token) {
            return bad(&format!("the token for {} is not valid", s.name));
        }
        let user = login.user.as_ref().or(s.user.as_ref());
        let basic = match user {
            Some(u) if is_user(u) => {
                Base64::encode_string(format!("{u}:{}", login.token).as_bytes())
            }
            None if !s.is_basic() => String::new(),
            _ => return bad(&format!("the user for {} is missing or not valid", s.name)),
        };
        for i in &s.inject {
            // the token is last, so that nothing in it is taken for a placeholder
            let value = i.format.replace("{basic}", &basic);
            let value = value.replace("{token}", &login.token);
            if !is_value(&value) {
                return bad(&format!("the token for {} is not valid", s.name));
            }
            out += &format!("{} {}: {value}\n", i.host, i.header);
        }
    }
    Ok(out + "end\n")
}

/// The archive for podman volume import. Both files belong to the proxy; `source`
/// comes last, so it is never there without the tokens
fn archive(lines: &str, source: &str) -> std::io::Result<Vec<u8>> {
    let mut tar = tar::Builder::new(Vec::new());
    for (name, text) in [(TOKENS, lines), (SOURCE, source)] {
        let mut h = tar::Header::new_ustar();
        h.set_size(text.len() as u64);
        h.set_mode(0o600);
        h.set_uid(PROXY_UID);
        h.set_gid(PROXY_UID);
        tar.append_data(&mut h, name, text.as_bytes())?;
    }
    tar.into_inner()
}

/// The text of `source` in an archive of podman volume export
fn source_in(archive: &[u8]) -> Option<String> {
    let mut tar = tar::Archive::new(archive);
    for e in tar.entries().ok()? {
        let mut e = e.ok()?;
        // the folder itself can be an entry too, which has no name
        if e.path().ok()?.file_name().is_some_and(|n| n == SOURCE) {
            let mut text = String::new();
            e.read_to_string(&mut text).ok()?;
            return Some(text);
        }
    }
    None
}

/// What podman volume inspect says about the volume
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Volume {
    driver: String,
    labels: Option<BTreeMap<String, String>>,
    options: Option<BTreeMap<String, String>>,
}

/// What differs from the volume that sbxctr makes; one on the disk would keep the
/// tokens
fn volume_problem(project: &str, text: &str) -> Option<&'static str> {
    let Ok([v]) = serde_json::from_str::<[Volume; 1]>(text) else {
        return Some("podman volume inspect does not show it");
    };
    let is = |map: &Option<BTreeMap<String, String>>, k: &str, want: &str| {
        map.as_ref()
            .and_then(|m| m.get(k))
            .is_some_and(|v| v == want)
    };
    if !is(&v.labels, PROJECT, project) {
        return Some("it was not made for this project");
    }
    let memory = v.driver == "local" && is(&v.options, "type", "tmpfs");
    (!memory || !is(&v.options, "o", VOLUME_OPTIONS))
        .then_some("it is not in memory as it should be")
}

impl Tokens {
    pub fn is_empty(&self) -> bool {
        self.services.is_empty()
    }

    /// The hosts that need a token, for Squid; none without a service, so that the
    /// list of the image applies
    pub fn hosts(&self) -> Option<Vec<String>> {
        let hosts = self.services.iter().flat_map(|s| &s.inject);
        (!self.is_empty()).then(|| hosts.map(|i| i.host.clone()).collect())
    }

    /// The variables of the agent with their dummy values
    pub fn env(&self) -> impl Iterator<Item = &(String, String)> {
        self.services.iter().flat_map(|s| &s.env)
    }

    /// What the container of `role` was made for: another value needs up, as start
    /// takes the container as it is
    pub fn label(&self, role: &str) -> String {
        let parts: Vec<String> = match role {
            PROXY => self.hosts().unwrap_or_default(),
            _ => self.env().map(|(k, v)| format!("{k}={v}")).collect(),
        };
        match parts.is_empty() {
            true => String::new(),
            false => sys::sha256_text(&parts.join("\0")),
        }
    }

    /// A hash of all that decides about the tokens in the proxy: the encrypted file
    /// and the definitions
    fn source(&self) -> Result<String> {
        let mut parts = vec![sys::sha256(&self.file)?];
        for s in &self.services {
            parts.extend([s.name.clone(), s.user.clone().unwrap_or_default()]);
            let headers = s.inject.iter();
            parts.extend(headers.map(|i| format!("{} {}: {}", i.host, i.header, i.format)));
        }
        Ok(sys::sha256_text(&parts.join("\0")))
    }

    fn names(&self) -> String {
        let names: Vec<&str> = self.services.iter().map(|s| s.name.as_str()).collect();
        names.join(", ")
    }

    /// Asks age for the tokens and returns the archive for the proxy
    fn ask(&self, source: &str) -> Result<Vec<u8>> {
        let logins = parse(
            &self.file,
            &age::decrypt(&self.file, self.identity.as_deref())?,
        )?;
        let lines = lines(&self.services, &logins, &self.file)?;
        archive(&lines, source).or_fail("cannot pack the tokens")
    }
}

impl App {
    /// The volume of the proxy with the tokens
    pub fn token_volume(&self) -> String {
        format!("{}.{TOKENS}", self.name)
    }

    // --- settings ---

    /// The age file and the identity, without a check whether they exist
    fn token_files(&mut self) -> Result<(String, Option<String>)> {
        let file = self.setting("tokens", "file");
        let identity = self.get("tokens", "identity");
        let mut named = vec![("file", &file)];
        named.extend(identity.iter().map(|i| ("identity", i)));
        for (key, path) in named {
            if agent_can_write(&self.root, path) {
                self.ui.problem(
                    format!("[tokens] {key} {path} is in a folder of the agent"),
                    "move the file out of mnt-workspaces/ and mnt-home/",
                )?;
            }
        }
        if let Some(i) = identity.as_ref().filter(|i| !sys::is_file(i)) {
            self.ui.problem(
                format!("[tokens] identity {i} is not a file"),
                "name the file with your age key, or remove the key identity to use a passphrase",
            )?;
        }
        self.check_age(identity.as_deref())?;
        Ok((file, identity))
    }

    fn check_age(&mut self, identity: Option<&str>) -> Result<()> {
        if !sys::has("age") {
            self.ui
                .problem("age not found, which decrypts the tokens", self.tool_fix())?;
        }
        let yubikey = identity
            .filter(|i| sys::is_file(i))
            .is_some_and(|i| sys::read(i).is_ok_and(|t| t.contains("AGE-PLUGIN-YUBIKEY")));
        if yubikey && !sys::has("age-plugin-yubikey") {
            self.ui.problem(
                "age-plugin-yubikey not found, which [tokens] identity needs",
                self.tool_fix(),
            )?;
        }
        Ok(())
    }

    /// Checks [tokens] and the definitions of its services, before any change. With
    /// a problem, config validate goes on without tokens
    pub fn check_tokens(&mut self) -> Result<Tokens> {
        // config validate has a line for each of them already
        let broken = self.broken.iter().find(|(_, id)| id.starts_with("tokens."));
        if let Some((file, id)) = broken.filter(|_| !self.ui.report) {
            let key = id.trim_start_matches("tokens.");
            return Err(fail_hint(
                format!("{key} for [tokens] in {file} cannot be used"),
                "correct it as the warning says",
            ));
        }
        let mut names: Vec<String> = Vec::new();
        for n in self.setting("tokens", "use").lines() {
            if !names.iter().any(|o| o == n) {
                names.push(n.into());
            }
        }
        if names.is_empty() {
            return Ok(Tokens::default());
        }
        let (mut found, mut problems) = (Vec::new(), Vec::new());
        for n in &names {
            match services::find(&self.root, n) {
                Ok(s) => found.push(s),
                Err(p) => problems.push(p),
            }
        }
        let reserved: Vec<String> = agent_env("").into_iter().map(|(k, _)| k).collect();
        problems.extend(services::conflicts(&found, &reserved));
        self.ui.problems(&problems)?;
        let (file, identity) = self.token_files()?;
        if !sys::is_file(&file) {
            self.ui.problem(
                format!("[tokens] file {file} is missing"),
                format!("run '{} config tokens {}'", prog(), names[0]),
            )?;
        }
        if !problems.is_empty() {
            return Ok(Tokens::default());
        }
        Ok(Tokens {
            services: found,
            file,
            identity,
        })
    }

    // --- the proxy ---

    /// Makes the volume when it is missing, and checks it
    pub fn ready_token_volume(&self) -> Result<()> {
        let name = self.token_volume();
        let (label, opts) = (
            format!("--label={PROJECT}={}", self.name),
            format!("--opt=o={VOLUME_OPTIONS}"),
        );
        podman_out(
            [
                "volume",
                "create",
                "--ignore",
                &label,
                "--opt=type=tmpfs",
                "--opt=device=tmpfs",
                &opts,
                &name,
            ],
            &format!("cannot create the volume {name}"),
        )?;
        let text = podman_out(
            ["volume", "inspect", &name],
            &format!("cannot read the settings of the volume {name}"),
        )?;
        match volume_problem(&self.name, &text) {
            None => Ok(()),
            Some(why) => Err(fail_hint(
                format!("the volume {name} is not one of the sandbox: {why}"),
                format!(
                    "see 'podman volume inspect {name}'; remove it with 'podman volume rm {name}'"
                ),
            )),
        }
    }

    pub fn remove_token_volume(&mut self) -> Result<()> {
        let name = self.token_volume();
        let filter = format!("--filter=label={PROJECT}={}", self.name);
        let all = podman_out(
            ["volume", "ls", "--format={{.Name}}", &filter],
            &format!("cannot list the volumes of '{}'", self.name),
        )?;
        if all.lines().any(|l| l == name) {
            podman_out(
                ["volume", "rm", &name],
                &format!("cannot remove the volume {name}"),
            )?;
            self.ui.ok(&name, "Removed", "volume");
        }
        Ok(())
    }

    /// Whether the proxy has the tokens of this source. They are gone after a stop,
    /// and `source` with them, so nothing on the disk can be wrong about it
    fn has_tokens(&self, source: &str) -> Result<bool> {
        let o = sys::capture(podman(["volume", "export", &self.token_volume()]))?;
        Ok(o.code == 0 && source_in(o.out.as_bytes()).is_some_and(|s| s == source))
    }

    /// Asks for the tokens, unless the proxy has them and `stays`. This comes before
    /// any change: a wrong passphrase must not cost a running agent its tokens
    pub fn prepare_tokens(&mut self, t: &Tokens, stays: bool) -> Result<Prepared> {
        if t.is_empty() {
            return Ok(None);
        }
        let source = t.source()?;
        if stays && self.has_tokens(&source)? {
            return Ok(None);
        }
        self.ui.close_work();
        Ok(Some((t.ask(&source)?, source)))
    }

    /// Gives a proxy that runs its tokens
    pub fn send_tokens(&mut self, t: &Tokens, prepared: Prepared) -> Result<()> {
        if t.is_empty() {
            return Ok(());
        }
        let name = self.token_volume();
        if let Some((archive, source)) = prepared {
            let o = sys::feed(podman(["volume", "import", &name, "-"]), archive)?;
            // Podman reports no error when the proxy does not run, and the tokens are lost
            if o.code != 0 || !self.has_tokens(&source)? {
                return Err(fail_hint(
                    "the proxy did not get the tokens",
                    format!(
                        "see 'podman logs {}', then run '{} up'",
                        self.container(PROXY),
                        prog()
                    ),
                ));
            }
        }
        self.ui.ok(&name, "Loaded", &t.names());
        Ok(())
    }

    // --- the agent ---

    /// Runs the tools of the services in the agent, as its user. They come through a
    /// pipe, so nothing of them runs on the host, and no mount is needed. Only warns
    pub fn run_service_tools(&mut self, t: &Tokens) -> Result<()> {
        const RUN: &str = r#"f=$(mktemp) && cat >"$f" && chmod 700 "$f" || exit; "$f" </dev/null; s=$?; rm -f "$f"; exit $s"#;
        for s in &t.services {
            let Some(tool) = &s.tool else { continue };
            let args = [
                "exec",
                "-i",
                &self.container(crate::container::AGENT),
                "sh",
                "-c",
                RUN,
            ];
            let o = sys::feed(podman(args), tool.clone())?;
            if o.code == 0 {
                continue;
            }
            let last = o.err.trim_end().lines().last().unwrap_or("no message");
            self.ui.warn(
                format!(
                    "the tool of the service {} failed in the agent: {last}",
                    s.name
                ),
                format!("programs that use {} there can ask for a login", s.name),
            );
        }
        Ok(())
    }

    // --- config tokens ---

    /// CF-82: sets the login of a service in the age file, and keeps the others
    pub fn config_tokens(&mut self, a: &TokensArgs) -> Result<()> {
        self.load_config()?;
        let name = match a.args.as_slice() {
            [name] => name,
            [] => return Err(usage("service required")),
            // not quoted, as it can be the token
            _ => {
                return Err(usage_hint(
                    "unexpected argument after the service",
                    "give no token as an argument: the command asks for it, or reads it from stdin",
                ));
            }
        };
        let s = services::find(&self.root, name)?;
        let (file, identity) = self.token_files()?;
        let identity = identity.as_deref();
        let old = match sys::exists(&file) {
            true => age::decrypt(&file, identity)?,
            false => String::new(),
        };
        parse(&file, &old)?;
        let mut doc: toml_edit::DocumentMut = old
            .parse()
            .map_err(|_| fail(format!("{file} holds no TOML")))?;

        let token = age::ask_secret(&format!("Token for {name} (not shown): "))?;
        if !is_token(&token) {
            return Err(fail_hint(
                "this is not a token",
                "a token is one word without blanks; run the command again",
            ));
        }
        // a comment above the section stays
        let mut entry = toml_edit::Table::new();
        if let Some(old) = doc.get(name).and_then(|i| i.as_table()) {
            entry.clone_from(old);
            entry.clear();
        }
        if s.is_basic() {
            let default = s
                .user
                .as_deref()
                .map(|u| format!(" [{u}]"))
                .unwrap_or_default();
            let user = self.ui.ask(&format!("User for {name}{default}: "))?;
            if !user.is_empty() {
                entry["user"] = toml_edit::value(user);
            } else if s.user.is_none() {
                return Err(fail_hint(
                    format!("{name} needs a user"),
                    services::USER_HINT,
                ));
            }
        }
        entry["token"] = toml_edit::value(token);
        doc[name.as_str()] = toml_edit::Item::Table(entry);
        let new = doc.to_string();
        // the same check as in up, before the old file is gone
        lines(std::slice::from_ref(&s), &parse(&file, &new)?, &file)?;

        let sealed = age::encrypt(&new, identity)?;
        let word = if sys::exists(&file) {
            "Updated"
        } else {
            "Created"
        };
        write_private(&file, &sealed)?;
        self.ui.ok(&file, word, name);
        if let Some(def) = &s.file {
            self.ui.line(
                crate::ui::Kind::Skip,
                name,
                "Defined",
                &format!("in {def}"),
                "",
            );
        }
        let used = self.setting("tokens", "use").lines().any(|n| n == name);
        self.ui.print_hint(&match used {
            true => format!("run '{} up' to give it to the proxy", prog()),
            false => format!(
                "add use = [\"{name}\"] under [tokens] in sbxctr.toml, or for all projects in {}",
                crate::config::user_config_path()
            ),
        });
        Ok(())
    }
}

/// Writes a file that only the user can read, by a rename: a failure keeps the old
/// one. A link stays, and the file that it leads to is replaced
fn write_private(file: &str, data: &[u8]) -> Result<()> {
    let file = sys::real(file);
    let dir = sys::parent(&file);
    sys::mkdir(&dir)?;
    let what = || format!("cannot write {file}");
    let mut tmp = tempfile::Builder::new()
        .prefix(".tokens.")
        .permissions(std::fs::Permissions::from_mode(0o600))
        .tempfile_in(&dir)
        .or_fail(what())?;
    tmp.write_all(data).or_fail(what())?;
    tmp.as_file().sync_all().or_fail(what())?;
    tmp.persist(&file).map_err(|e| e.error).or_fail(what())?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::services::Inject;

    fn service(name: &str, host: &str, format: &str, user: Option<&str>) -> Service {
        Service {
            name: name.into(),
            file: None,
            user: user.map(String::from),
            env: Vec::new(),
            inject: vec![Inject {
                host: host.into(),
                header: "Authorization".into(),
                format: format.into(),
            }],
            tool: None,
        }
    }

    fn made(s: &Service, text: &str) -> Result<String> {
        lines(std::slice::from_ref(s), &parse("f", text)?, "f")
    }

    #[test]
    fn each_host_gets_its_whole_header() {
        let bearer = service("a", "a.org", "Bearer {token}", None);
        let text = "[a]\ntoken = \"t{basic}\"\n[b]\ntoken = \"unused\"\n";
        assert_eq!(
            made(&bearer, text).unwrap(),
            "a.org Authorization: Bearer t{basic}\nend\n"
        );
        // the user of the age file wins over that of the definition
        let mut basic = service("a", "a.org", "Basic {basic}", Some("def"));
        let auth = |plain: &str| {
            format!(
                "a.org Authorization: Basic {}\nend\n",
                Base64::encode_string(plain.as_bytes())
            )
        };
        assert_eq!(made(&basic, "[a]\ntoken = \"p\"").unwrap(), auth("def:p"));
        assert_eq!(
            made(&basic, "[a]\nuser = \"me\"\ntoken = \"p\\\"q\"").unwrap(),
            auth("me:p\"q")
        );
        basic.user = None;
        assert!(made(&basic, "[a]\ntoken = \"p\"").is_err());
    }

    #[test]
    fn no_message_shows_a_token() {
        let s = service("a", "a.org", "Bearer {token}", None);
        for (text, line) in [
            ("[a]\ntoken = \"SECRET", 2),
            ("[a]\ntoken = SECRET", 2),
            ("SECRET", 1),
            ("a = \"SECRET\"", 1),
            ("[a]\ntoken = \"SECRET\"\nSECRET = 1", 3),
            ("[a]\ntoken = [\"SECRET\"]", 2),
            ("[SECRET]", 1),
        ] {
            let e = format!("{:?}", made(&s, text).unwrap_err());
            assert!(!e.contains("SECRET"), "{e}");
            assert!(
                e.contains(&format!("line {line} of the decrypted f")),
                "{e}"
            );
        }
        for token in [
            "",
            "SECRET x",
            "SECRET\\nx",
            "SECRET\\\"",
            "SECRET\\\\",
            "SECRETé",
            "SECRET\\u001b",
        ] {
            let e = format!(
                "{:?}",
                made(&s, &format!("[a]\ntoken = \"{token}\"")).unwrap_err()
            );
            assert!(
                !e.contains("SECRET") && e.contains("the token for a is not valid"),
                "{e}"
            );
        }
    }

    #[test]
    fn the_archive_belongs_to_the_proxy_and_names_its_source() {
        let a = archive("x\nend\n", "hash").unwrap();
        assert_eq!(source_in(&a).unwrap(), "hash");
        let mut tar = tar::Archive::new(a.as_slice());
        let all: Vec<(String, u64, u64, u32)> = tar
            .entries()
            .unwrap()
            .map(|e| {
                let e = e.unwrap();
                let h = e.header();
                (
                    e.path().unwrap().display().to_string(),
                    h.uid().unwrap(),
                    h.gid().unwrap(),
                    h.mode().unwrap(),
                )
            })
            .collect();
        assert_eq!(
            all,
            [
                ("tokens".into(), 13, 13, 0o600),
                ("source".into(), 13, 13, 0o600)
            ]
        );
        assert_eq!(source_in(&archive("x", "").unwrap()[..512]), None);
        assert_eq!(source_in(b""), None);
    }

    #[test]
    fn only_a_volume_in_memory_is_taken() {
        let good = r#"[{"Driver":"local","Labels":{"sbxctr.project":"d"},"Options":{"type":"tmpfs","device":"tmpfs","o":"size=1m,mode=0700,uid=13,gid=13","SIZE":"1m"}}]"#;
        assert_eq!(volume_problem("d", good), None);
        for (from, to) in [
            ("\"d\"", "\"e\""),
            ("\"local\"", "\"x\""),
            ("\"type\":\"tmpfs\",", ""),
            ("mode=0700", "mode=0777"),
        ] {
            assert!(
                volume_problem("d", &good.replace(from, to)).is_some(),
                "{from}"
            );
        }
        for bad in ["", "[]", "[{}]"] {
            assert!(volume_problem("d", bad).is_some());
        }
    }
}
