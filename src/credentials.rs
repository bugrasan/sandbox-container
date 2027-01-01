//! The credentials of the user for the proxy (AD-102): from the age file on the host,
//! through a pipe, into a volume in memory that only the proxy mounts. No secret is
//! in a message, an argument, a variable, or a plain file

use std::collections::BTreeMap;
use std::io::Read;
use std::time::Duration;

use base64ct::{Base64, Encoding};
use serde::Deserialize;

use crate::age;
use crate::app::{App, file_value, prog};
use crate::config::find_key;
use crate::container::{AGENT, Owner, PROJECT, PROXY, agent_env, podman, podman_out};
use crate::definitions::{self, Definition, File, is_user, is_value};
use crate::error::{Error, IoContext, Result, fail_hint};
use crate::isolation::{Isolation, isolation_of};
use crate::proxy::agent_can_write;
use crate::ssh::container_has_sshd;
use crate::sys;

/// Where the proxy reads the credentials
pub const TARGET: &str = "/run/credentials";
/// The file for proxy-credential, and the one that says where it comes from
const HEADERS: &str = "credentials";
const SOURCE: &str = "source";
/// The name of the credential file for each host, for a later proxy
const OWNERS: &str = "owners";
/// Without uid and gid, the proxy cannot open the volume after a stop and a start:
/// Podman gives it to the user of the container only the first time
fn volume_options(id: u64) -> String {
    format!("size=1m,mode=0700,uid={id},gid={id}")
}

/// What a script in the agent gets: the agent decides what it does, so it must not hold
/// up sbxctr or fill the memory of the host
const SCRIPT_TIME: Duration = Duration::from_secs(60);
const SCRIPT_OUTPUT: u64 = 64 * 1024;

/// The variable of the agent with the names of those that credentials set, so that
/// they go when the credential is disabled
const ENV_NAMES: &str = "SBXCTR_CREDENTIAL_ENV";

/// The folder of the enabled files, and the files of age
#[derive(Clone, Default)]
pub struct Place {
    pub enabled: String,
    pub age_file: String,
    pub identity: Option<String>,
}

/// The enabled credentials; without one with a login, there is nothing to send
#[derive(Default)]
pub struct Credentials {
    pub enabled: Vec<Definition>,
    /// The enabled files without a login, with their hosts
    open: Vec<(String, Vec<String>)>,
    place: Place,
}

/// The variables that sbxctr sets in the agent itself
pub fn reserved() -> Vec<String> {
    let own = agent_env("").into_iter().map(|(k, _)| k);
    own.chain([ENV_NAMES.to_string()]).collect()
}

/// Whether proxies with these labels give a login to the same hosts, so that one can
/// take the credentials for the other
pub fn same_logins(a: &str, b: &str) -> bool {
    a.split('/').next() == b.split('/').next()
}

/// Whether the proxy with this label was made for the file `name`
pub fn uses(label: &str, name: &str) -> bool {
    files_in(label).iter().any(|n| n == name)
}

/// The names of the files that the proxy with this label was made for
pub fn files_in(label: &str) -> Vec<String> {
    let parts = label.split('/').filter_map(|p| p.split(':').next());
    let names = parts.flat_map(|p| p.split(',')).filter(|n| !n.is_empty());
    names.map(str::to_string).collect()
}

/// The archive for the proxy and its source; none when the proxy has the credentials
pub type Prepared = Option<(Vec<u8>, String)>;

/// What the running proxy has: the lines for proxy-credential, their source, and the
/// file that each host got its login from
#[derive(Default)]
pub struct Held {
    lines: String,
    source: String,
    owners: String,
}

impl Held {
    /// The lines without those of other files than `all`
    fn of(&self, all: &[Definition]) -> String {
        let owned = |host: &str| {
            let mut of = all
                .iter()
                .filter(|d| d.inject.hosts.iter().any(|h| h == host));
            of.any(|d| {
                self.owners
                    .lines()
                    .any(|l| l == format!("{host} {}", d.name))
            })
        };
        let kept = self
            .lines
            .lines()
            .filter(|l| l.split_once(' ').is_some_and(|(h, _)| owned(h)));
        kept.map(|l| format!("{l}\n")).collect::<String>() + "end\n"
    }
}

/// A credential in the age file
#[derive(Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Secret {
    user: Option<String>,
    secret: String,
}

pub type Secrets = BTreeMap<String, Secret>;

/// Reads the decrypted text of `file`. The message has only the line: the reason of
/// the TOML library can quote a secret
pub fn parse(file: &str, text: &str) -> Result<Secrets> {
    toml_edit::de::from_str(text).map_err(|e| {
        let line = sys::line_at(text, e.span().map_or(0, |s| s.start));
        fail_hint(
            format!("line {line} of the decrypted {file} is not valid"),
            "each credential has a section such as [claude] with secret = \"...\", and user = \"...\" where it needs one",
        )
    })
}

/// Whether a text can be a secret: one line, without a blank at its ends
pub fn is_secret(t: &str) -> bool {
    !t.is_empty() && t.trim() == t && !t.contains(char::is_control)
}

/// The lines for proxy-credential (AD-95): one per host with its whole header
pub fn lines(all: &[Definition], secrets: &Secrets, file: &str) -> Result<String> {
    let mut out = String::new();
    for d in all {
        let name = &d.name;
        let again = format!(
            "run '{0} cred set {name}', or '{0} cred disable {name}'",
            prog()
        );
        let bad = |why: String| Err(fail_hint(format!("{why} in {file}"), again.as_str()));
        let Some(s) = secrets.get(name) else {
            return bad(format!("there is no credential for {name}"));
        };
        if !is_secret(&s.secret) {
            return bad(format!("the secret of {name} is not valid"));
        }
        let user = s.user.as_ref().or(d.user.as_ref());
        let basic = match user {
            Some(u) if is_user(u) => Base64::encode_string(format!("{u}:{}", s.secret).as_bytes()),
            None if !d.is_basic() => String::new(),
            _ => return bad(format!("the user of {name} is missing or not valid")),
        };
        // the secret is last, so that nothing in it is taken for a placeholder
        let value = d.inject.format.replace("{basic}", &basic);
        let value = value.replace("{secret}", &s.secret);
        if !is_value(&value) {
            return bad(format!("the secret of {name} is not valid"));
        }
        for h in &d.inject.hosts {
            out += &format!("{h} {}: {value}\n", d.inject.header);
        }
    }
    Ok(out + "end\n")
}

/// The archive for podman volume import. All files belong to user `id`, the proxy; `source`
/// comes last, so it is never there without the credentials
fn archive(id: u64, lines: &str, owners: &str, source: &str) -> std::io::Result<Vec<u8>> {
    let mut tar = tar::Builder::new(Vec::new());
    for (name, text) in [(HEADERS, lines), (OWNERS, owners), (SOURCE, source)] {
        let mut h = tar::Header::new_ustar();
        h.set_size(text.len() as u64);
        h.set_mode(0o600);
        h.set_uid(id);
        h.set_gid(id);
        tar.append_data(&mut h, name, text.as_bytes())?;
    }
    tar.into_inner()
}

/// The text of the file `name` in an archive of podman volume export
pub fn text_in(archive: &[u8], name: &str) -> Option<String> {
    let mut tar = tar::Archive::new(archive);
    for e in tar.entries().ok()? {
        let mut e = e.ok()?;
        // the folder itself can be an entry too, which has no name
        if e.path().ok()?.file_name().is_some_and(|n| n == name) {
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
/// credentials
fn volume_problem(project: &str, id: u64, text: &str) -> Option<&'static str> {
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
    (!memory || !is(&v.options, "o", &volume_options(id)))
        .then_some("it is not in memory as it should be")
}

impl Credentials {
    pub fn of(enabled: Vec<Definition>, place: Place) -> Self {
        Self {
            enabled,
            place,
            ..Self::default()
        }
    }

    pub fn is_empty(&self) -> bool {
        self.enabled.is_empty()
    }

    /// The hosts that need a credential, for Squid; none without a credential, so that
    /// the list of the image applies
    pub fn hosts(&self) -> Option<Vec<String>> {
        let hosts = self.enabled.iter().flat_map(|d| &d.inject.hosts);
        (!self.is_empty()).then(|| hosts.cloned().collect())
    }

    /// A line per host with the name of its file
    fn owners(&self) -> Vec<String> {
        let of = |d: &Definition| {
            let hosts = d.inject.hosts.iter();
            hosts.map(|h| format!("{h} {}", d.name)).collect::<Vec<_>>()
        };
        self.enabled.iter().flat_map(of).collect()
    }

    /// All hosts that the enabled files open, with and without a login (AD-104)
    pub fn open_hosts(&self) -> Vec<String> {
        let mut all = self.hosts().unwrap_or_default();
        all.extend(self.open.iter().flat_map(|(_, h)| h.iter().cloned()));
        all
    }

    /// Leaves out the files that `stays` refuses, and returns their names
    pub fn retain(&mut self, stays: impl Fn(&str) -> bool) -> Vec<String> {
        let logins = self.enabled.iter().map(|d| &d.name);
        let all = logins.chain(self.open.iter().map(|(n, _)| n));
        let out = all.filter(|n| !stays(n)).cloned().collect();
        self.enabled.retain(|d| stays(&d.name));
        self.open.retain(|(n, _)| stays(n));
        out
    }

    /// What the proxy was made for: with another value it needs up, as start takes the
    /// container as it is. `<names>:<hash>` of the files with a login, and after a slash
    /// of the others
    pub fn label(&self) -> String {
        let part = |all: Vec<(&String, &Vec<String>)>| {
            if all.is_empty() {
                return String::new();
            }
            let names: Vec<&str> = all.iter().map(|(n, _)| n.as_str()).collect();
            let text = all.iter().map(|(n, h)| format!("{n} {}", h.join(" ")));
            let text: Vec<String> = text.collect();
            format!("{}:{}", names.join(","), sys::sha256_text(&text.join("\0")))
        };
        let logins = self.enabled.iter().map(|d| (&d.name, &d.inject.hosts));
        let logins = part(logins.collect());
        match part(self.open.iter().map(|(n, h)| (n, h)).collect()) {
            open if open.is_empty() => logins,
            open => format!("{logins}/{open}"),
        }
    }

    /// The variables of the agent, and the one with their names
    pub fn env(&self) -> Vec<(String, String)> {
        let mut all: Vec<(String, String)> =
            self.enabled.iter().flat_map(|d| d.env.clone()).collect();
        if !all.is_empty() {
            let names: Vec<&str> = all.iter().map(|(k, _)| k.as_str()).collect();
            all.push((ENV_NAMES.into(), names.join(",")));
        }
        all
    }

    /// A hash of all that decides about the headers in the proxy: the encrypted file
    /// and the definitions
    pub fn source(&self) -> Result<String> {
        let mut parts = vec![sys::sha256(&self.place.age_file)?];
        for d in &self.enabled {
            parts.extend([d.name.clone(), d.user.clone().unwrap_or_default()]);
            parts.extend(d.inject.hosts.iter().cloned());
            parts.push(format!("{}: {}", d.inject.header, d.inject.format));
        }
        Ok(sys::sha256_text(&parts.join("\0")))
    }

    fn names(&self) -> String {
        let names: Vec<&str> = self.enabled.iter().map(|d| d.name.as_str()).collect();
        names.join(", ")
    }

    /// Asks age for the secrets and returns the archive for the proxy
    fn ask(&self, id: u64, source: &str) -> Result<Vec<u8>> {
        let file = &self.place.age_file;
        let secrets = parse(file, &age::decrypt(file, self.place.identity.as_deref())?)?;
        let lines = lines(&self.enabled, &secrets, file)?;
        let owners = self.owners().join("\n");
        archive(id, &lines, &owners, source).or_fail("cannot pack the credentials")
    }

    /// The archive for a proxy that gets its credentials from `held`, without age. They
    /// count as up to date only when they were, which `before` says: the credentials
    /// with the files that were disabled. Else the next up must ask age
    pub fn keep(&self, id: u64, held: &Held, before: &Credentials) -> Result<(Vec<u8>, String)> {
        let source = match (before.source(), self.source()) {
            (Ok(old), Ok(new)) if old == held.source => new,
            _ => held.source.clone(),
        };
        let owners = self.owners().join("\n");
        let archive = archive(id, &held.of(&self.enabled), &owners, &source);
        Ok((archive.or_fail("cannot pack the credentials")?, source))
    }
}

/// The options of podman update that bring the variables of the agent from `now` to
/// `want`; none when nothing changes
fn env_options(now: &[String], want: &[(String, String)]) -> Vec<String> {
    let value = |k: &str| {
        now.iter()
            .find_map(|e| e.strip_prefix(k)?.strip_prefix('='))
    };
    let names: Vec<&str> = want.iter().map(|(k, _)| k.as_str()).collect();
    let names = names.join(",");
    let old = value(ENV_NAMES).unwrap_or_default();
    let mut out: Vec<String> = Vec::new();
    for (k, v) in want.iter().filter(|(k, v)| value(k) != Some(v)) {
        out.push(format!("--env={k}={v}"));
    }
    let gone = |k: &&str| !k.is_empty() && !want.iter().any(|(w, _)| w == k);
    out.extend(
        old.split(',')
            .filter(gone)
            .map(|k| format!("--unsetenv={k}")),
    );
    if old != names {
        out.push(match names.is_empty() {
            true => format!("--unsetenv={ENV_NAMES}"),
            false => format!("--env={ENV_NAMES}={names}"),
        });
    }
    out
}

impl App {
    /// Whether a container of the project runs
    pub fn is_running(&self, role: &str) -> Result<bool> {
        let found = self.containers(&self.owner())?;
        Ok(found.get(role).is_some_and(|f| f.running))
    }

    // --- settings ---

    /// Whether the credentials belong to this project alone (AD-103)
    pub fn own_credentials(&self) -> bool {
        !self.is_shared() && !self.root.is_empty()
    }

    /// Where the enabled files and the secrets are: those of the user for the shared
    /// proxy, and own ones for a project with its own proxy. This one gets those of
    /// the user only when the project itself names them, never through the user file
    pub fn credential_place(&self) -> Place {
        let own = self.own_credentials();
        let key = |k: &str, own_place: &str| {
            let set = ["project", "env"].contains(&self.origin("proxy.credentials", k));
            match own && !set {
                true => format!("{}/{own_place}", self.local_dir()),
                false => self.setting("proxy.credentials", k),
            }
        };
        Place {
            enabled: key("folder", "credentials"),
            age_file: key("age_file", "credentials.age"),
            identity: self.get("proxy.credentials", "age_identity"),
        }
    }

    /// The place of the shared proxy, whatever the project says
    pub fn user_place(&self) -> Place {
        let key = |k: &str| {
            file_value(&self.user, &format!("proxy.credentials.{k}"))
                .unwrap_or_else(|| find_key("proxy.credentials", k).default_value())
        };
        Place {
            enabled: key("folder"),
            age_file: key("age_file"),
            identity: None,
        }
    }

    /// Checks age and the paths of its files; not whether the age file is there
    pub fn check_age(&mut self, place: &Place) -> Result<()> {
        let mut named = vec![("folder", &place.enabled), ("age_file", &place.age_file)];
        named.extend(place.identity.iter().map(|i| ("age_identity", i)));
        for (key, path) in named {
            if agent_can_write(&self.root, path) {
                self.ui.problem(
                    format!("{key} {path} is in a folder of the agent"),
                    "move it out of mnt-workspaces/ and mnt-home/",
                )?;
            }
        }
        let identity = place.identity.as_ref();
        if let Some(i) = identity.filter(|i| !sys::is_file(i)) {
            self.ui.problem(
                format!("age_identity {i} is not a file"),
                "name the file with your age key, or remove the key age_identity to use a passphrase",
            )?;
        }
        if !sys::has("age") {
            self.ui.problem(
                "age not found, which decrypts the credentials",
                self.tool_fix(),
            )?;
        }
        let yubikey = identity
            .filter(|i| sys::is_file(i))
            .is_some_and(|i| sys::read(i).is_ok_and(|t| t.contains("AGE-PLUGIN-YUBIKEY")));
        if yubikey && !sys::has("age-plugin-yubikey") {
            self.ui.problem(
                "age-plugin-yubikey not found, which age_identity needs",
                self.tool_fix(),
            )?;
        }
        Ok(())
    }

    /// Fails for a key of [proxy.credentials] with a value of a wrong type
    pub fn check_credential_keys(&mut self) -> Result<()> {
        // config validate has checked it already
        if !self.ui.report {
            self.check_mode()?;
        }
        let mine = |id: &str| id.starts_with("proxy.credentials.");
        // config validate has a line for each of them already
        let broken = self.broken.iter().find(|(_, id)| mine(id));
        if let Some((file, id)) = broken.filter(|_| !self.ui.report) {
            let key = id.trim_start_matches("proxy.credentials.");
            return Err(fail_hint(
                format!("{key} for [proxy.credentials] in {file} cannot be used"),
                "correct it as the warning says",
            ));
        }
        Ok(())
    }

    /// Checks the enabled files and the settings of age, before any change. With a
    /// problem, config validate goes on without credentials
    pub fn check_credentials(&mut self) -> Result<Credentials> {
        let c = self.check_credential_files()?;
        // without a login, age is not needed
        let Some(first) = c.enabled.first() else {
            return Ok(c);
        };
        self.check_age(&c.place)?;
        if !sys::is_file(&c.place.age_file) {
            self.ui.problem(
                format!(
                    "there is no credential for {}: {} is missing",
                    first.name, c.place.age_file
                ),
                format!(
                    "run '{0} cred set {1}', or '{0} cred disable {1}'",
                    prog(),
                    first.name
                ),
            )?;
        }
        Ok(c)
    }

    /// Checks the enabled files alone
    pub fn check_credential_files(&mut self) -> Result<Credentials> {
        self.check_credential_keys()?;
        let place = self.credential_place();
        let set = match self.own_credentials() {
            true => ["project", "env"].contains(&self.origin("proxy.credentials", "folder")),
            false => self.origin("proxy.credentials", "folder") != "default",
        };
        if !sys::is_dir(&place.enabled) && set {
            self.ui.problem(
                format!(
                    "folder {} for [proxy.credentials] is missing",
                    place.enabled
                ),
                "create it, or remove the key",
            )?;
        }
        let (mut found, mut open, mut problems) = (Vec::new(), Vec::new(), Vec::new());
        for n in definitions::names(&place.enabled) {
            match definitions::load(&self.root, &place.enabled, &n) {
                Ok(File::Login(d)) => found.push(d),
                Ok(File::Open(hosts)) => open.push((n, hosts)),
                Err(p) => problems.push(p),
            }
        }
        problems.extend(definitions::conflicts(&found, &reserved()));
        self.ui.problems(&problems)?;
        if !problems.is_empty() {
            return Ok(Credentials::default());
        }
        Ok(Credentials {
            enabled: found,
            open,
            place,
        })
    }

    // --- the proxy ---

    /// Makes the volume when it is missing, and checks it
    pub fn ready_credential_volume(&self, owner: &Owner) -> Result<()> {
        let isolation = self.isolation(PROXY)?;
        let name = owner.credential_volume(isolation);
        let (label, opts) = (
            format!("--label={PROJECT}={}", owner.name),
            format!("--opt=o={}", volume_options(isolation.proxy_id())),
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
        match volume_problem(&owner.name, isolation.proxy_id(), &text) {
            None => Ok(()),
            Some(why) => Err(fail_hint(
                format!("the volume {name} is not one of the sandbox: {why}"),
                format!(
                    "see 'podman volume inspect {name}'; remove it with 'podman volume rm {name}'"
                ),
            )),
        }
    }

    /// Removes the volumes of an owner, but not the one that a proxy with the
    /// isolation `kept` uses
    pub fn remove_credential_volumes(
        &mut self,
        owner: &Owner,
        kept: Option<Isolation>,
    ) -> Result<()> {
        let filter = format!("--filter=label={PROJECT}={}", owner.name);
        let all = podman_out(
            ["volume", "ls", "--format={{.Name}}", &filter],
            &format!("cannot list the volumes of '{}'", owner.name),
        )?;
        let kept = kept.map(|i| owner.credential_volume(i));
        let names = [Isolation::Container, Isolation::MicroVm].map(|i| owner.credential_volume(i));
        for name in names.iter().filter(|n| Some(*n) != kept.as_ref()) {
            if all.lines().any(|l| l == name) {
                podman_out(
                    ["volume", "rm", name],
                    &format!("cannot remove the volume {name}"),
                )?;
                self.ui.ok(name, "Removed", "volume");
            }
        }
        Ok(())
    }

    /// Whether the proxy has the credentials of this source. They are gone after a stop,
    /// and `source` with them, so nothing on the disk can be wrong about it
    fn has_credentials(&self, owner: &Owner, source: &str) -> Result<bool> {
        let o = sys::capture(podman([
            "volume",
            "export",
            &owner.credential_volume(self.isolation(PROXY)?),
        ]))?;
        Ok(o.code == 0 && text_in(o.out.as_bytes(), SOURCE).is_some_and(|s| s == source))
    }

    /// Asks for the credentials, unless the proxy has them and `stays`. This comes before
    /// any change: a wrong passphrase must not cost a running agent its credentials
    pub fn prepare_credentials(
        &mut self,
        owner: &Owner,
        c: &Credentials,
        stays: bool,
    ) -> Result<Prepared> {
        if c.is_empty() {
            return Ok(None);
        }
        let source = c.source()?;
        if stays && self.has_credentials(owner, &source)? {
            return Ok(None);
        }
        self.ui.close_work();
        let id = self.isolation(PROXY)?.proxy_id();
        Ok(Some((c.ask(id, &source)?, source)))
    }

    /// What the running proxy has of the credentials
    pub fn held_credentials(&self, owner: &Owner) -> Result<Held> {
        let name = owner.credential_volume(isolation_of(&owner.container(PROXY))?);
        let what = format!("cannot read the credentials in the volume {name}");
        let text = podman_out(["volume", "export", &name], &what)?;
        let file = |name| text_in(text.as_bytes(), name).unwrap_or_default();
        Ok(Held {
            lines: file(HEADERS),
            source: file(SOURCE),
            owners: file(OWNERS),
        })
    }

    /// Gives a proxy that runs its credentials
    pub fn send_credentials(
        &mut self,
        owner: &Owner,
        c: &Credentials,
        prepared: Prepared,
    ) -> Result<()> {
        if c.is_empty() {
            return Ok(());
        }
        let name = owner.credential_volume(self.isolation(PROXY)?);
        // another project can have stopped the shared proxy since it had them
        let prepared = match prepared {
            None => self.prepare_credentials(owner, c, true)?,
            some => some,
        };
        if let Some((archive, source)) = prepared {
            let o = sys::feed(podman(["volume", "import", &name, "-"]), archive)?;
            // Podman reports no error when the proxy does not run, and the credentials are lost
            if o.code != 0 || !self.has_credentials(owner, &source)? {
                return Err(fail_hint(
                    "the proxy did not get the credentials",
                    format!(
                        "see 'podman logs {}', then run '{} up'",
                        owner.container(PROXY),
                        prog()
                    ),
                ));
            }
        }
        self.ui.ok(&name, "Loaded", &c.names());
        Ok(())
    }

    // --- the agent ---

    /// Sets up the agent that runs: the variables of all enabled credentials first,
    /// then the scripts, or only that of `only`. New sessions in the agent see the
    /// variables at once, and the container stays the same
    pub fn provision_agent(&mut self, c: &Credentials, only: Option<&str>) -> Result<()> {
        let agent = self.container(AGENT);
        let isolation = isolation_of(&agent)?;
        let text = podman_out(
            [
                "inspect",
                "--type=container",
                "--format={{json .Config.Env}}",
                &agent,
            ],
            &format!("cannot read the variables of {agent}"),
        )?;
        let now: Vec<String> = serde_json::from_str(&text).unwrap_or_default();
        let want: Vec<(String, String)> = c.enabled.iter().flat_map(|d| d.env.clone()).collect();
        let options = env_options(&now, &want);
        if !options.is_empty() {
            if !isolation.changes_env() {
                return Err(fail_hint(
                    format!(
                        "the variables of {agent} are not those of the enabled credentials, and cannot change with isolation = \"{}\"",
                        isolation.name()
                    ),
                    format!("run '{} up', which makes the agent new", prog()),
                ));
            }
            let mut args = vec!["update".to_string()];
            args.extend(options);
            args.push(agent.clone());
            podman_out(&args, &format!("cannot set the variables of {agent}"))?;
        }
        for d in &c.enabled {
            if only.is_some_and(|n| n != d.name) || d.script.is_none() {
                continue;
            }
            if isolation.has_exec() || container_has_sshd(&agent)? {
                self.run_script(&agent, d)?;
            } else {
                self.ui.warn(
                    format!("the script of the credential {} cannot run in the agent, as a microVM has no exec, and its image no sshd", d.name),
                    "programs that use it there can ask for a login; its variables and its hosts work",
                );
            }
        }
        Ok(())
    }

    /// Runs the script of a credential in the agent, as its user. One command copies
    /// it through a pipe, runs it, and removes it, so nothing of it runs on the host or
    /// stays behind. Only warns, also when it does not end
    fn run_script(&mut self, agent: &str, d: &Definition) -> Result<()> {
        const RUN: &str = r#"f=$(mktemp) && cat >"$f" && chmod 700 "$f" || exit; "$f" </dev/null; s=$?; rm -f "$f"; exit $s"#;
        let Some(script) = &d.script else {
            return Ok(());
        };
        let mut limit = SCRIPT_TIME;
        if cfg!(feature = "test-hooks") && sys::env("SBXCTR_TEST_SCRIPT_TIME").is_some() {
            limit = Duration::from_secs(1);
        }
        let run = match isolation_of(agent)?.has_exec() {
            true => podman(["exec", "-i", agent, "sh", "-c", RUN]),
            false => match self.ssh_command(agent, &["sh", "-c", RUN].map(Into::into), false) {
                Ok(c) => c,
                // wait_ssh has warned already
                Err(Error::Fail { msg, .. }) => {
                    self.ui.warn(
                        format!("the script of the credential {} cannot run: {msg}", d.name),
                        format!("run '{} cred provision {}' later", prog(), d.name),
                    );
                    return Ok(());
                }
                Err(e) => return Err(e),
            },
        };
        let why = match sys::feed_limited(run, script.clone(), limit, SCRIPT_OUTPUT)? {
            Some(o) if o.code == 0 => {
                self.ui.ok(&d.name, "Provisioned", "");
                return Ok(());
            }
            Some(o) => {
                let last = o.err.trim_end().lines().last().unwrap_or("no message");
                format!("failed in the agent: {last}")
            }
            None => format!("did not end in the agent within {}s", limit.as_secs()),
        };
        self.ui.warn(
            format!("the script of the credential {} {why}", d.name),
            format!(
                "programs that use it there can ask for a login; run '{} cred provision {}' again",
                prog(),
                d.name
            ),
        );
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::definitions::Inject;

    fn definition(name: &str, hosts: &[&str], format: &str, user: Option<&str>) -> Definition {
        Definition {
            name: name.into(),
            user: user.map(String::from),
            env: Vec::new(),
            inject: Inject {
                hosts: hosts.iter().map(|h| h.to_string()).collect(),
                header: "Authorization".into(),
                format: format.into(),
            },
            script: None,
        }
    }

    fn made(d: &Definition, text: &str) -> Result<String> {
        lines(std::slice::from_ref(d), &parse("f", text)?, "f")
    }

    #[test]
    fn each_host_gets_its_whole_header() {
        let bearer = definition("a", &["a.org", "b.org"], "Bearer {secret}", None);
        let text = "[a]\nsecret = \"t{basic}\"\n[b]\nsecret = \"unused\"\n";
        assert_eq!(
            made(&bearer, text).unwrap(),
            "a.org Authorization: Bearer t{basic}\nb.org Authorization: Bearer t{basic}\nend\n"
        );
        // the user of the age file wins over that of the definition
        let mut basic = definition("a", &["a.org"], "Basic {basic}", Some("def"));
        let auth = |plain: &str| {
            let b = Base64::encode_string(plain.as_bytes());
            format!("a.org Authorization: Basic {b}\nend\n")
        };
        assert_eq!(made(&basic, "[a]\nsecret = \"p\"").unwrap(), auth("def:p"));
        let own = "[a]\nuser = \"me\"\nsecret = \"p\\\"q r\"";
        assert_eq!(made(&basic, own).unwrap(), auth("me:p\"q r"));
        basic.user = None;
        assert!(made(&basic, "[a]\nsecret = \"p\"").is_err());
    }

    #[test]
    fn no_message_shows_a_secret() {
        let d = definition("a", &["a.org"], "Bearer {secret}", None);
        for (text, line) in [
            ("[a]\nsecret = \"SECRET", 2),
            ("[a]\nsecret = SECRET", 2),
            ("SECRET", 1),
            ("a = \"SECRET\"", 1),
            ("[a]\nsecret = \"SECRET\"\nSECRET = 1", 3),
            ("[a]\nsecret = [\"SECRET\"]", 2),
            ("[SECRET]", 1),
        ] {
            let e = format!("{:?}", made(&d, text).unwrap_err());
            assert!(!e.contains("SECRET"), "{e}");
            assert!(
                e.contains(&format!("line {line} of the decrypted f")),
                "{e}"
            );
        }
        for secret in [
            "",
            " SECRET",
            "SECRET\\nx",
            "SECRET\\\"",
            "SECRET\\\\",
            "SECRETé",
            "SECRET\\u001b",
        ] {
            let e = made(&d, &format!("[a]\nsecret = \"{secret}\"")).unwrap_err();
            let e = format!("{e:?}");
            assert!(
                !e.contains("SECRET") && e.contains("the secret of a is not valid"),
                "{e}"
            );
        }
    }

    #[test]
    fn only_changed_variables_are_set_and_old_ones_go() {
        let now = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let want = |v: &[(&str, &str)]| {
            v.iter()
                .map(|(a, b)| (a.to_string(), b.to_string()))
                .collect::<Vec<_>>()
        };
        let two = want(&[("A", "x y"), ("B", "2")]);
        assert_eq!(
            env_options(&now(&["PATH=/bin", "B=1"]), &two),
            [
                "--env=A=x y",
                "--env=B=2",
                "--env=SBXCTR_CREDENTIAL_ENV=A,B"
            ]
        );
        let set = now(&["A=x y", "B=2", "SBXCTR_CREDENTIAL_ENV=A,B"]);
        assert!(env_options(&set, &two).is_empty());
        assert_eq!(
            env_options(&set, &two[1..]),
            ["--unsetenv=A", "--env=SBXCTR_CREDENTIAL_ENV=B"]
        );
        assert_eq!(
            env_options(&set, &[]),
            [
                "--unsetenv=A",
                "--unsetenv=B",
                "--unsetenv=SBXCTR_CREDENTIAL_ENV"
            ]
        );
        // a variable of the image is not touched
        assert!(env_options(&now(&["C=1"]), &[]).is_empty());
    }

    #[test]
    fn the_archive_belongs_to_the_proxy_and_names_its_source() {
        let a = archive(13, "x\nend\n", "h n", "hash").unwrap();
        assert_eq!(text_in(&a, SOURCE).unwrap(), "hash");
        assert_eq!(text_in(&a, HEADERS).unwrap(), "x\nend\n");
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
                ("credentials".into(), 13, 13, 0o600),
                ("owners".into(), 13, 13, 0o600),
                ("source".into(), 13, 13, 0o600)
            ]
        );
        assert_eq!(
            text_in(&archive(0, "x", "", "").unwrap()[..512], SOURCE),
            None
        );
        assert_eq!(text_in(b"", SOURCE), None);
    }

    #[test]
    fn the_label_names_the_files() {
        let mut c = Credentials {
            enabled: vec![definition("a", &["a.org"], "{secret}", None)],
            open: vec![("o".into(), vec!["o.org".into()])],
            ..Default::default()
        };
        let both = c.label();
        assert!(uses(&both, "a") && uses(&both, "o") && !uses(&both, "b"));
        assert_eq!(c.retain(|n| n == "a"), ["o"]);
        assert!(same_logins(&c.label(), &both) && !uses(&c.label(), "o"));
        assert_eq!(c.retain(|_| false), ["a"]);
        assert_eq!(c.label(), "");
        assert!(!uses("", "a"));
    }

    #[test]
    fn a_login_stays_only_with_the_file_that_it_is_from() {
        let all = "a.org Authorization: Bearer b.org x\nb.org X-Api-Key: y\nend\n";
        let held = Held {
            lines: all.into(),
            owners: "a.org a\nb.org b".into(),
            source: String::new(),
        };
        let d = |name: &str, host: &str| definition(name, &[host], "{secret}", None);
        assert_eq!(held.of(&[d("b", "b.org")]), "b.org X-Api-Key: y\nend\n");
        assert_eq!(
            held.of(&[d("a", "a.org"), d("b", "b.org"), d("c", "c.org")]),
            all
        );
        // another file for the same host, and none at all
        assert_eq!(held.of(&[d("c", "a.org")]), "end\n");
        assert_eq!(held.of(&[]), "end\n");
        assert_eq!(Held::default().of(&[d("a", "a.org")]), "end\n");
    }

    #[test]
    fn only_a_volume_in_memory_is_taken() {
        let good = r#"[{"Driver":"local","Labels":{"sbxctr.project":"d"},"Options":{"type":"tmpfs","device":"tmpfs","o":"size=1m,mode=0700,uid=13,gid=13","SIZE":"1m"}}]"#;
        assert_eq!(volume_problem("d", 13, good), None);
        assert!(volume_problem("d", 0, good).is_some());
        for (from, to) in [
            ("\"d\"", "\"e\""),
            ("\"local\"", "\"x\""),
            ("\"type\":\"tmpfs\",", ""),
            ("mode=0700", "mode=0777"),
        ] {
            assert!(
                volume_problem("d", 13, &good.replace(from, to)).is_some(),
                "{from}"
            );
        }
        for bad in ["", "[]", "[{}]"] {
            assert!(volume_problem("d", 13, bad).is_some());
        }
    }
}
