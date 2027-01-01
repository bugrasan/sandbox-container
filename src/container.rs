//! The containers of a project, made with the Podman CLI (AD-97): their settings,
//! the check of these settings, and the steps from none to running

use std::collections::{BTreeMap, BTreeSet};
use std::net::Ipv4Addr;
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use std::time::Duration;

use serde::Deserialize;

use crate::app::{App, prog};
use crate::ca;
use crate::credentials::{self, Credentials, Prepared, same_logins};
use crate::error::{Error, Result, fail, fail_hint};
use crate::images::Image;
use crate::isolation::{self, Isolation};
use crate::network::{Addresses, PROXY_PORT, mac};
use crate::pm::RELATIVE;
use crate::proxy::{Open, ProxyFiles};
use crate::shared::{self, not_renewed};
use crate::ssh::image_has_sshd;
use crate::sys::{self, Output, env, re, real};
use crate::ui::Kind;

/// The labels of a container; the first one also of a network
pub const PROJECT: &str = "sbxctr.project";
pub const ROLE: &str = "sbxctr.role";
const ROOT: &str = "sbxctr.root";
/// The hash of the settings and the image: another one makes a new container
const CONFIG: &str = "sbxctr.config";
/// The enabled credentials that the proxy was made for (Credentials::label)
const CREDENTIALS: &str = "sbxctr.credentials";
/// Whether the proxy is open, and until when (Open::label)
const OPEN: &str = "sbxctr.open";
/// The folder of the CA that the container uses
const CA: &str = "sbxctr.ca";

pub const AGENT: &str = "agent";
pub const PROXY: &str = "proxy";

/// How much is kept of the output of a command that sbxctr runs in the agent by itself
pub const AGENT_OUTPUT: u64 = 64 * 1024;
/// The exit status of such a command that took too long, as that of timeout
pub const TIMED_OUT: i32 = 124;

/// How long such a command may take. The agent decides what it does, so it must not hold
/// up sbxctr or fill the memory of the host
pub fn agent_time() -> Duration {
    let test = cfg!(feature = "test-hooks") && env("SBXCTR_TEST_AGENT_TIME").is_some();
    Duration::from_secs(if test { 1 } else { 60 })
}

/// The table of ps: a locked image shows its whole digest, so the default table
/// is too wide; without "sha256:", 36 characters keep our image names and 7 of
/// the digest
const PS_TABLE: &str = r#"table {{.Names}}\t{{printf "%.36s" (join (split .Image "sha256:") "")}}\t{{.RunningFor}}\t{{.Status}}\t{{.Ports}}"#;

/// A bind mount of a container
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Bind {
    pub source: String,
    pub target: String,
    /// ro, rw, z, and Z, comma-separated
    pub mode: String,
}

impl Bind {
    /// The value of --mount. Unlike --volume it creates no missing source, and a
    /// path can hold a colon. The value is one CSV record
    fn option(&self) -> String {
        let mut fields = vec![
            "type=bind".to_string(),
            format!("source={}", self.source),
            format!("target={}", self.target),
        ];
        for m in self.mode.split(',') {
            match m {
                "ro" => fields.push("ro".into()),
                "z" => fields.push("relabel=shared".into()),
                "Z" => fields.push("relabel=private".into()),
                _ => {}
            }
        }
        let quote = |f: String| match f.contains([',', '"', '\n']) {
            true => format!("\"{}\"", f.replace('"', "\"\"")),
            false => f,
        };
        fields.into_iter().map(quote).collect::<Vec<_>>().join(",")
    }
}

/// Whom a container or network belongs to: a project, or all of them (AD-103)
#[derive(Clone)]
pub struct Owner {
    /// The name of the project; the first part of the container names
    pub name: String,
    /// The project folder
    pub root: String,
    /// The folder with the files that sbxctr makes for the proxy
    pub files: String,
}

impl Owner {
    pub fn container(&self, role: &str) -> String {
        format!("{}.{role}", self.name)
    }

    /// The volume in memory with the credentials for its proxy. Its owner cannot
    /// change, so that of a microVM is another one
    pub fn credential_volume(&self, isolation: Isolation) -> String {
        let end = match isolation {
            Isolation::MicroVm => "credentials-vm",
            Isolation::Container | Isolation::GVisor => "credentials",
        };
        format!("{}.{end}", self.container(PROXY))
    }
}

/// The settings of a container
pub struct Spec {
    pub owner: Owner,
    role: &'static str,
    pub isolation: Isolation,
    /// The CPUs and the memory in MiB of a microVM
    vm: (u64, u64),
    /// The ID of the image that is on this machine
    image: String,
    /// What the user set, for ps
    reference: String,
    /// Whether the name can stand for another image now, so that only the ID counts
    by_id: bool,
    uid: u32,
    /// Whether this user is you on the host, for files that both sides edit. Else
    /// it is an unprivileged user there, so a way out of the container gives nothing
    keep_id: bool,
    /// Its networks, with the address in those where it is fixed
    networks: Vec<(String, Option<Ipv4Addr>)>,
    /// The networks of agents that a proxy joins. They can change while it runs, so
    /// the hash leaves them out
    pub joined: Vec<(String, Ipv4Addr)>,
    /// A read-only root file system with these folders in memory
    memory: &'static [&'static str],
    env: Vec<(String, String)>,
    binds: Vec<Bind>,
    /// The name of a volume, mounted read-only, and its place
    volume: Option<(String, &'static str)>,
    /// The label CREDENTIALS; empty for the agent, whose variables can change
    credentials: String,
    open: Open,
    /// A hash of the mounted files that the container reads only at its start; the
    /// mounts themselves name only the paths
    contents: String,
    /// Empty: that of the image
    workdir: String,
    stop_timeout: u32,
    health: Option<String>,
    /// Empty: that of the image
    command: Vec<String>,
    /// More words of the command, which make no new container when they change
    late: Vec<String>,
}

impl Spec {
    pub fn name(&self) -> String {
        self.owner.container(self.role)
    }

    /// The options of podman create that decide about the hash
    fn options(&self) -> Vec<String> {
        let id = self.uid;
        let mut o: Vec<String> = [
            "--init",
            "--pull=never",
            "--http-proxy=false",
            "--cap-drop=all",
            "--security-opt=no-new-privileges",
        ]
        .map(String::from)
        .to_vec();
        o.push(match self.isolation.restarts() {
            // after a crash only: Podman starts the other kind after a reboot too
            true if self.open == Open::UntilStop => "--restart=on-failure".into(),
            true => "--restart=unless-stopped".into(),
            false => "--restart=no".into(),
        });
        o.push(format!("--user={id}:{id}"));
        o.push(match self.keep_id {
            true => format!("--userns=keep-id:uid={id},gid={id}"),
            false => "--userns=host".into(),
        });
        o.extend(self.networks.iter().map(|(name, ip)| match ip {
            Some(ip) => format!("--network={name}:ip={ip}"),
            None => format!("--network={name}"),
        }));
        if self.role == PROXY {
            // it is in the networks of several agents, and must not connect them
            o.push("--sysctl=net.ipv4.ip_forward=0".into());
        }
        o.push(format!("--stop-timeout={}", self.stop_timeout));
        if self.isolation == Isolation::MicroVm {
            o.extend(self.vm_options());
            // TERM does not arrive in the VM. INT does, as a typed Ctrl-C: it ends
            // Squid, but no shell, and the end of a normal agent is a KILL too
            o.push(match self.role {
                PROXY => "--stop-signal=INT".into(),
                _ => "--stop-signal=KILL".into(),
            });
            if self.role == AGENT {
                // its one terminal, for attach. Podman would write all that is on it
                // to the journal of the host
                o.extend(["--interactive", "--tty", "--log-driver=none"].map(String::from));
            }
        }
        if !self.memory.is_empty() {
            o.push("--read-only".into());
            o.push("--read-only-tmpfs=false".into());
            o.extend(self.memory.iter().map(|m| format!("--tmpfs={m}")));
        }
        o.extend(self.env.iter().map(|(k, v)| format!("--env={k}={v}")));
        o.extend(self.binds.iter().map(|b| format!("--mount={}", b.option())));
        o.extend(
            self.volume.iter().map(|(name, target)| {
                format!("--mount=type=volume,source={name},target={target},ro")
            }),
        );
        if !self.workdir.is_empty() {
            o.push(format!("--workdir={}", self.workdir));
        }
        if let Some(h) = self.health.as_ref().filter(|_| self.isolation.has_exec()) {
            o.push(format!("--health-cmd={h}"));
            o.push("--health-interval=2s".into());
            o.push("--health-timeout=5s".into());
            o.push("--health-start-period=30s".into());
            o.push("--health-retries=15".into());
        }
        o
    }

    /// The size of a microVM, and a network card of its own through passt. Without
    /// it, crun passes each connection to the host side, and local servers fail:
    /// those of Squid for its helpers, and those of development tools in the agent
    fn vm_options(&self) -> [String; 3] {
        let (cpus, memory) = self.vm;
        [
            format!("--annotation=krun.cpus={cpus}"),
            format!("--annotation=krun.ram_mib={memory}"),
            "--annotation=krun.use_passt=1".into(),
        ]
    }

    /// Whether container `found` has these settings. The mounted files are read at
    /// each start of a container, so other files on the disk can be in use although
    /// the settings are the same
    pub fn is_up_to_date(&self, found: &Found, files: &ProxyFiles) -> bool {
        found.config == self.hash() && files.in_place(&self.owner.files)
    }

    fn hash(&self) -> String {
        let mut parts = self.options();
        parts.push(self.isolation.name().into());
        parts.push(self.image.clone());
        parts.push(self.contents.clone());
        parts.extend(self.command.iter().cloned());
        if self.open != Open::No {
            parts.push(self.open.label().into());
        }
        sys::sha256_text(&parts.join("\0"))
    }
}

/// A container that Podman lists for the project
pub struct Found {
    pub running: bool,
    pub config: String,
    pub credentials: String,
    pub open: Open,
}

/// What a new proxy takes over from the old one, and the lock under which it was read
pub struct Kept {
    pub credentials: (Vec<u8>, String),
    pub lock: Option<shared::SharedLock>,
}

impl Found {
    /// Whether this is a proxy that was open only until it stopped. It must not start
    /// again
    pub fn is_leftover(&self) -> bool {
        !self.running && self.open == Open::UntilStop
    }

    /// Whether the proxy was made for credentials with a login
    pub fn has_logins(&self) -> bool {
        !same_logins(&self.credentials, "")
    }
}

/// What podman inspect says about the walls of a container
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Inspect {
    /// The ID of the image
    image: String,
    #[serde(rename = "OCIRuntime", default)]
    runtime: String,
    effective_caps: Option<Vec<String>>,
    bounding_caps: Option<Vec<String>>,
    config: InspectConfig,
    host_config: HostConfig,
    network_settings: NetworkSettings,
    mounts: Option<Vec<InspectMount>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct NetworkSettings {
    networks: Option<BTreeMap<String, Joined>>,
}

#[derive(Deserialize)]
struct Joined {
    /// Empty while the container is stopped
    #[serde(rename = "IPAddress", default)]
    address: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct InspectMount {
    r#type: String,
    #[serde(default)]
    name: String,
    source: String,
    destination: String,
    #[serde(rename = "RW")]
    writable: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct InspectConfig {
    user: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct HostConfig {
    network_mode: String,
    pid_mode: String,
    ipc_mode: String,
    /// "private" with keep-id, else empty
    userns_mode: String,
    devices: Option<Vec<serde_json::Value>>,
    privileged: bool,
    readonly_rootfs: bool,
    security_opt: Option<Vec<String>>,
}

/// IV-01: what differs from the settings that `spec` asked for
fn broken_walls(spec: &Spec, text: &str) -> Vec<String> {
    let all: Vec<Inspect> = match serde_json::from_str(text) {
        Ok(v) => v,
        Err(e) => return vec![format!("podman inspect cannot be read: {e}")],
    };
    let [i] = all.as_slice() else {
        return vec!["podman inspect does not show one container".into()];
    };
    let mut out = Vec::new();
    if i.image != spec.image {
        out.push("it has another image".into());
    }
    if Isolation::of_runtime(&i.runtime) != spec.isolation {
        out.push(format!("its runtime is '{}'", i.runtime));
    }
    let caps = i.effective_caps.iter().chain(&i.bounding_caps).flatten();
    let caps: BTreeSet<&String> = caps.collect();
    if !caps.is_empty() {
        let list: Vec<&str> = caps.iter().map(|c| c.as_str()).collect();
        out.push(format!("it has the capabilities {}", list.join(", ")));
    }
    let h = &i.host_config;
    if h.privileged {
        out.push("it is privileged".into());
    }
    let opts = h.security_opt.iter().flatten();
    if !opts.into_iter().any(|o| o == "no-new-privileges") {
        out.push("it can gain privileges".into());
    }
    // a namespace of the host or of another container has another mode
    if h.network_mode != "bridge" {
        out.push(format!("its network mode is {}", h.network_mode));
    }
    let networks = i.network_settings.networks.iter().flatten();
    let networks: BTreeSet<&str> = networks.map(|(name, _)| name.as_str()).collect();
    let asked = spec.networks.iter().map(|(n, _)| n);
    let asked = asked.chain(spec.joined.iter().map(|(n, _)| n));
    if networks != asked.map(String::as_str).collect() {
        let list: Vec<&str> = networks.into_iter().collect();
        out.push(format!("its networks are '{}'", list.join(", ")));
    }
    if h.pid_mode == "host" || h.ipc_mode == "host" {
        out.push("it shares the processes or the memory of the host".into());
    }
    if h.devices.iter().flatten().next().is_some() {
        out.push("it has devices of the host".into());
    }
    if (h.userns_mode == "private") != spec.keep_id {
        out.push("its users are mapped in another way".into());
    }
    for m in i.mounts.iter().flatten() {
        // a volume that the image asks for has a random name and is empty
        let own = m.r#type == "volume" && re!("^[0-9a-f]{64}$").is_match(&m.name);
        let volume = spec.volume.as_ref().is_some_and(|(name, target)| {
            m.r#type == "volume" && m.name == *name && m.destination == *target
        });
        if volume {
            if m.writable {
                out.push(format!("it can write {}", m.destination));
            }
            continue;
        }
        let asked = spec.binds.iter().find(|b| {
            m.r#type == "bind" && b.target == m.destination && real(&b.source) == real(&m.source)
        });
        match asked {
            None if own => {}
            None => out.push(format!("it mounts {} at {}", m.source, m.destination)),
            Some(b) if m.writable && b.mode.split(',').any(|o| o == "ro") => {
                out.push(format!("it can write {}", m.destination));
            }
            Some(_) => {}
        }
    }
    if !spec.memory.is_empty() && !h.readonly_rootfs {
        out.push("its root file system is writable".into());
    }
    let user = format!("{0}:{0}", spec.uid);
    if i.config.user != user {
        out.push(format!("its user is '{}', not {user}", i.config.user));
    }
    out
}

fn unhealthy(name: &str, limit: u64) -> Error {
    fail_hint(
        format!("the proxy is not healthy within {limit}s"),
        format!("see 'podman logs {name}', or raise proxy_timeout"),
    )
}

/// The error of a command that needs a container
fn missing(name: &str) -> Error {
    fail_hint(
        format!("container {name} does not exist"),
        format!("run '{} up'", prog()),
    )
}

/// The name of a container that is not checked yet
fn unchecked(name: &str) -> String {
    format!("{name}.new")
}

/// podman with these arguments and without input
pub fn podman<I: IntoIterator<Item = S>, S: AsRef<std::ffi::OsStr>>(args: I) -> Command {
    let mut c = Command::new("podman");
    c.args(args).stdin(Stdio::null());
    c
}

/// Runs podman and returns its output; its errors become the error `what`
pub fn podman_out<I: IntoIterator<Item = S>, S: AsRef<std::ffi::OsStr>>(
    args: I,
    what: &str,
) -> Result<String> {
    let o = sys::capture(podman(args))?;
    if o.code != 0 {
        let err = o.err.trim_end();
        let last = err.lines().last().unwrap_or("no message");
        return Err(fail(format!(
            "{what}: {}",
            last.trim_start_matches("Error: ")
        )));
    }
    Ok(o.out)
}

/// The networks of a container, with its addresses while it runs
pub fn networks_of(name: &str) -> Result<BTreeMap<String, String>> {
    let what = format!("cannot read the networks of {name}");
    let text = podman_out(["inspect", "--type=container", name], &what)?;
    let all: Vec<Inspect> =
        serde_json::from_str(&text).map_err(|e| fail(format!("{what}: {e}")))?;
    let networks = all.into_iter().filter_map(|i| i.network_settings.networks);
    Ok(networks.flatten().map(|(n, j)| (n, j.address)).collect())
}

/// The path of the socket of the running Podman machine (macOS); untested on
/// macOS (MAC-06)
pub fn machine_socket() -> Result<String> {
    if !sys::has("podman") {
        return Err(fail("podman not found"));
    }
    static SOCKET: OnceLock<String> = OnceLock::new();
    if let Some(s) = SOCKET.get() {
        return Ok(s.clone());
    }
    let inspect = |form: &str| -> Result<String> {
        let o = sys::capture(podman(["machine", "inspect", "--format", form]))?;
        Ok(if o.code == 0 {
            o.out.trim().to_string()
        } else {
            String::new()
        })
    };
    let state = inspect("{{.State}}")?;
    let sock = inspect("{{.ConnectionInfo.PodmanSocket.Path}}")?;
    if state != "running" || sock.is_empty() {
        return Err(fail_hint(
            "podman machine is not running",
            "run 'podman machine start'",
        ));
    }
    Ok(SOCKET.get_or_init(|| sock).clone())
}

/// The path of Podman's API socket, which answers the lookup of a digest (RD-01).
/// On Linux, systemd starts the service behind it
pub fn api_socket() -> Result<String> {
    if sys::is_mac() {
        return machine_socket();
    }
    let run = env("XDG_RUNTIME_DIR").ok_or_else(|| fail("XDG_RUNTIME_DIR is not set"))?;
    let mut c = Command::new("systemctl");
    c.args(["--user", "start", "podman.socket"]);
    // a failure, not an exit: up goes on without the socket (IM-17)
    let o = sys::capture(c)?;
    if o.code != 0 {
        let last = o.err.trim_end().lines().last().unwrap_or("no message");
        return Err(fail(format!("cannot start the socket of podman: {last}")));
    }
    Ok(format!("{run}/podman/podman.sock"))
}

/// The seconds of a pull policy that depends on the time; None for the others
pub fn pull_age(policy: &str) -> Option<i64> {
    let text = match policy {
        "daily" => "1d",
        "weekly" => "1w",
        p => p.strip_prefix("every_")?,
    };
    let mut secs = 0f64;
    for c in re!("([0-9]+)(ns|us|ms|s|m|h|d|w)").captures_iter(text) {
        let unit = match &c[2] {
            "ns" => 1e-9,
            "us" => 1e-6,
            "ms" => 1e-3,
            "s" => 1.0,
            "m" => 60.0,
            "h" => 3600.0,
            "d" => 86400.0,
            _ => 604_800.0,
        };
        secs += c[1].parse::<f64>().unwrap_or(f64::MAX) * unit;
    }
    Some(secs.min(1e12) as i64)
}

/// Whether Podman pulled `reference` in the last `age` seconds; unknown is no
fn pulled_since(reference: &str, age: i64) -> Result<bool> {
    let since = (sys::now() - age).to_string();
    let o = sys::capture(podman([
        "events",
        "--stream=false",
        "--since",
        &since,
        "--filter=event=pull",
        "--format={{.Name}}",
    ]))?;
    Ok(o.code == 0 && o.out.lines().any(|l| l == reference))
}

/// The ID of an image on this machine
fn image_id(reference: &str) -> Result<Option<String>> {
    let o = sys::capture(podman(["image", "inspect", "--format={{.Id}}", reference]))?;
    Ok((o.code == 0).then(|| o.out.trim().to_string()))
}

/// The variables that sbxctr sets in the agent, for a proxy with this address
pub fn agent_env(proxy: &str) -> Vec<(String, String)> {
    let proxy = format!("http://{proxy}:{PROXY_PORT}");
    // empty values override what the image or containers.conf sets
    let mut env: Vec<(&str, &str)> = vec![("HOME", crate::mounts::AGENT_HOME)];
    env.extend(["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"].map(|k| (k, &*proxy)));
    env.extend(["NO_PROXY", "no_proxy"].map(|k| (k, "localhost,127.0.0.1,::1")));
    env.extend(["ALL_PROXY", "all_proxy", "FTP_PROXY", "ftp_proxy"].map(|k| (k, "")));
    env.extend(
        [
            "NODE_USE_ENV_PROXY",
            "DISABLE_TELEMETRY",
            "DISABLE_ERROR_REPORTING",
        ]
        .map(|k| (k, "1")),
    );
    env.extend(ca::AGENT_ENV);
    env.into_iter().map(|(k, v)| (k.into(), v.into())).collect()
}

impl App {
    /// The project as the owner of its containers
    pub fn owner(&self) -> Owner {
        Owner {
            name: self.name.clone(),
            root: self.root.clone(),
            files: self.local_dir(),
        }
    }

    pub fn container(&self, role: &str) -> String {
        self.owner().container(role)
    }

    // --- images ---

    pub fn pull_image(&self, image: &str) -> Result<()> {
        sys::must(podman(["pull", "--", image]))
    }

    /// Pulls an image as its pull policy says (IM-03), and returns its ID
    pub fn ready_image(&self, i: &Image) -> Result<String> {
        let old = match pull_age(&i.pull) {
            Some(age) => !pulled_since(&i.image, age)?,
            None => i.pull == "always",
        };
        if old || (i.pull != "never" && image_id(&i.image)?.is_none()) {
            self.pull_image(&i.image)?;
        }
        image_id(&i.image)?.ok_or_else(|| {
            fail_hint(
                format!("the image {} is not on this machine", i.image),
                format!("pull it, or change pull_policy in [{}]", i.name),
            )
        })
    }

    // --- the settings of the containers ---

    pub fn image_of(&self, role: &str) -> &Image {
        let mut images = self.rt.images.iter();
        images.find(|i| i.name == role).expect("resolved images")
    }

    /// `image` is the ID of the image on this machine
    fn agent_spec(&mut self, image: String, at: &Addresses, c: &Credentials) -> Result<Spec> {
        let mut binds = vec![Bind {
            source: self.ws_dir(),
            target: "/workspaces".into(),
            mode: String::new(),
        }];
        binds.push(ca::agent_bind());
        binds.extend(self.mounts()?.binds(&self.mounts_dir()));
        let isolation = self.isolation(AGENT)?;
        let sshd = !isolation.has_exec() && image_has_sshd(&image)?;
        if sshd {
            binds.push(self.login_bind());
        }
        let mut env = agent_env(&at.proxy.to_string());
        if !isolation.changes_env() {
            env.extend(c.env());
        }
        Ok(Spec {
            owner: self.owner(),
            role: AGENT,
            isolation,
            vm: self.vm_size(AGENT)?,
            image,
            reference: self.image_of(AGENT).image.clone(),
            by_id: false,
            uid: 1000,
            keep_id: true,
            // the only way out is the proxy
            networks: vec![(self.container(AGENT), Some(at.agent))],
            joined: Vec::new(),
            memory: &[],
            env,
            binds,
            volume: None,
            credentials: String::new(),
            open: Open::No,
            contents: String::new(),
            workdir: self.rt.working_dir.clone(),
            stop_timeout: 10,
            health: None,
            command: match isolation.has_exec() {
                true => ["sleep", "infinity"].map(String::from).to_vec(),
                false => self.shell_command(sshd)?,
            },
            late: match !isolation.has_exec() && self.sets_relative_worktrees() {
                true => vec![RELATIVE.into()],
                false => Vec::new(),
            },
        })
    }

    pub fn proxy_spec(
        &self,
        owner: Owner,
        image: String,
        files: &ProxyFiles,
        c: &Credentials,
    ) -> Result<Spec> {
        let mut binds = vec![ca::proxy_bind()];
        binds.extend(files.binds(&owner.files, ""));
        let isolation = self.isolation(PROXY)?;
        Ok(Spec {
            role: PROXY,
            isolation,
            vm: self.vm_size(PROXY)?,
            image,
            reference: self.image_of(PROXY).image.clone(),
            by_id: false,
            uid: 13,
            // only you can open /dev/kvm; the VM is between the proxy and your user
            keep_id: isolation == Isolation::MicroVm,
            networks: vec![(owner.container(PROXY), None)],
            joined: Vec::new(),
            // Squid does not start without a writable /dev/shm (AD-95)
            // a full log leaves the space of /tmp for the certificates (AD-99)
            memory: &["/tmp", "/tmp/log:size=16m", "/dev/shm:size=64m"],
            env: Vec::new(),
            binds,
            volume: (!c.is_empty())
                .then(|| (owner.credential_volume(isolation), credentials::TARGET)),
            credentials: c.label(),
            owner,
            open: files.open,
            contents: files.contents(),
            workdir: String::new(),
            // longer than shutdown_lifetime of squid.conf (15 s), else Podman kills
            // Squid first
            stop_timeout: 45,
            // its name stands for its addresses in the networks, so a squid.conf that
            // listens only on the loopback address does not count as healthy
            health: Some(format!(
                r#"["bash","-c",": </dev/tcp/$HOSTNAME/{PROXY_PORT}"]"#
            )),
            command: Vec::new(),
            late: Vec::new(),
        })
    }

    // --- the state of the containers ---

    fn filter(&self) -> String {
        format!("--filter=label={PROJECT}={}", self.name)
    }

    /// The containers of an owner by role. One with another name, such as that of
    /// a `create` that did not end, does not count
    pub fn containers(&self, owner: &Owner) -> Result<BTreeMap<String, Found>> {
        let form = format!(
            "--format={{{{.Names}}}}|{{{{.State}}}}|{{{{.Label \"{CONFIG}\"}}}}|{{{{.Label \"{CREDENTIALS}\"}}}}|{{{{.Label \"{OPEN}\"}}}}"
        );
        let out = podman_out(
            [
                "ps",
                "-a",
                &format!("--filter=label={PROJECT}={}", owner.name),
                &form,
            ],
            &format!("cannot list the containers of '{}'", owner.name),
        )?;
        let mut all = BTreeMap::new();
        for l in out.lines() {
            if let [name, state, config, credentials, open] = l.split('|').collect::<Vec<_>>()[..]
                && let Some(role) = [AGENT, PROXY]
                    .into_iter()
                    .find(|r| owner.container(r) == name)
            {
                let f = Found {
                    running: state == "running",
                    config: config.into(),
                    credentials: credentials.into(),
                    open: Open::of_label(open),
                };
                all.insert(role.into(), f);
            }
        }
        Ok(all)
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
            machine_socket()?;
        }
        let form = format!("--format={{{{.Label \"{ROOT}\"}}}}");
        let out = podman_out(
            ["ps", "-a", &self.filter(), &form],
            &format!("cannot list the containers of '{}'", self.name),
        )?;
        for dir in out.lines().filter(|l| l.starts_with('/')) {
            if sys::is_dir(dir) && !sys::same_file(dir, &self.root) {
                return Err(fail_hint(
                    format!("the name '{}' is in use by {dir}", self.name),
                    format!("set another [project] name in {}", self.project_file()),
                ));
            }
        }
        Ok(())
    }

    // --- steps ---

    /// Removes what a `create` of container `name` left that a signal or a crash
    /// ended: a container that is not checked yet
    pub fn remove_unchecked(&self, name: &str) -> Result<()> {
        let new = unchecked(name);
        let what = format!("cannot remove {new}");
        podman_out(["rm", "--force", "--volumes", "--ignore", &new], &what).map(|_| ())
    }

    /// Creates a container and checks it. It gets its name only after the check
    /// (IV-02), so that no other command can start one that was not checked; and
    /// `old`, the container with that name, stays until then, so that a failure
    /// costs nothing
    fn create(&mut self, spec: &Spec, old: bool) -> Result<()> {
        let name = spec.name();
        self.remove_unchecked(&name)?;
        let made = self.create_checked(spec);
        if made.is_err() {
            // the error of the creation says more than one of this
            let _ = self.remove_unchecked(&name);
        }
        made?;
        if old && let Err(e) = self.remove(&name, None) {
            if spec.role == PROXY {
                // a signal, as a proxy takes long to stop: the agents that run need
                // one, so the change is completed first
                let _ = podman_out(["rm", "--force", "--volumes", "--ignore", &name], "");
                let _ = podman_out(["rename", &unchecked(&name), &name], "");
                let _ = podman_out(spec.isolation.start_args("start", &name), "");
            }
            return Err(e);
        }
        podman_out(
            ["rename", &unchecked(&name), &name],
            &format!("cannot create {name}"),
        )?;
        self.ui.ok(&name, "Created", "");
        Ok(())
    }

    fn create_checked(&self, spec: &Spec) -> Result<()> {
        let name = spec.name();
        let new = unchecked(&name);
        // an option of podman itself, so it comes first
        let mut args: Vec<String> = spec.isolation.runtime().into_iter().collect();
        args.extend(["create".into(), format!("--name={new}")]);
        for (label, value) in [
            (PROJECT, spec.owner.name.as_str()),
            (ROLE, spec.role),
            (ROOT, &spec.owner.root),
            (CONFIG, &spec.hash()),
            ("sbxctr.image", &spec.reference),
            (CA, &ca::dir()),
            (CREDENTIALS, &spec.credentials),
            (OPEN, spec.open.label()),
        ] {
            args.push(format!("--label={label}={value}"));
        }
        args.extend(spec.options());
        let joined = spec.joined.iter();
        args.extend(joined.map(|(net, ip)| format!("--network={net}:ip={ip},mac={}", mac(*ip))));
        // the reference keeps the name of the image in ps; the check compares its ID
        args.push("--".into());
        args.push(match spec.by_id {
            true => spec.image.clone(),
            false => spec.reference.clone(),
        });
        args.extend(spec.command.iter().chain(&spec.late).cloned());
        podman_out(&args, &format!("cannot create {name}"))?;
        let text = podman_out(
            ["inspect", "--type=container", &new],
            &format!("cannot read the settings of {name}"),
        )?;
        let broken = broken_walls(spec, &text);
        if !broken.is_empty() {
            return Err(fail_hint(
                format!(
                    "podman made {name} without the settings of the sandbox: {}; it is removed",
                    broken.join(", ")
                ),
                "check containers.conf and the version of podman",
            ));
        }
        Ok(())
    }

    pub fn remove(&mut self, name: &str, timeout: Option<u64>) -> Result<()> {
        self.stop_one(name, timeout)?;
        podman_out(
            ["rm", "--force", "--volumes", name],
            &format!("cannot remove {name}"),
        )?;
        self.ui.ok(name, "Removed", "");
        Ok(())
    }

    pub fn stop_one(&mut self, name: &str, timeout: Option<u64>) -> Result<()> {
        self.ui.working(name, "Stopping", "");
        let mut args = vec!["stop".to_string()];
        args.extend(timeout.map(|t| format!("--time={t}")));
        args.push(name.into());
        podman_out(&args, &format!("cannot stop {name}")).map(|_| ())
    }

    pub fn start_one(&mut self, name: &str) -> Result<()> {
        isolation::start("start", name)?;
        self.ui.ok(name, "Started", "");
        Ok(())
    }

    /// Makes the container of `spec` run; one with the same settings stays
    fn ensure(&mut self, spec: &Spec, found: Option<&Found>, force: bool) -> Result<()> {
        match found {
            Some(f) if f.config == spec.hash() && !force => {
                self.ensure_running(&spec.name(), found)
            }
            _ => {
                self.create(spec, found.is_some())?;
                self.start_one(&spec.name())
            }
        }
    }

    /// Polls the health of the proxy before the agent is used, for at most
    /// proxy_timeout seconds
    pub fn wait_proxy(&mut self, name: &str) -> Result<()> {
        let limit = self.rt.proxy_timeout;
        let deadline = sys::now() + limit as i64;
        self.ui.working(name, "Waiting", "until it is healthy");
        if !isolation::isolation_of(name)?.has_exec() {
            if sys::capture(self.probe(name, limit)?)?.code != 0 {
                return Err(unhealthy(name, limit));
            }
            self.ui.ok(name, "Healthy", "");
            return Ok(());
        }
        loop {
            if sys::capture(podman(["healthcheck", "run", name]))?.code == 0 {
                self.ui.ok(name, "Healthy", "");
                return Ok(());
            }
            if sys::now() >= deadline {
                return Err(unhealthy(name, limit));
            }
            sys::sleep(1)?;
        }
    }

    /// Asks a proxy in a microVM, which has no exec, until it answers: from a
    /// container with the same image, in the network that only the proxy uses. An
    /// open port is no proof, as passt opens it before Squid runs
    fn probe(&self, name: &str, limit: u64) -> Result<Command> {
        const ASK: &str = r#"until exec 3<>"/dev/tcp/$1/$2" && printf 'GET / HTTP/1.0\r\n\r\n' >&3 && read -t 1 -r line <&3 && [[ $line == HTTP/* ]]; do sleep 0.2; done"#;
        let address = networks_of(name)?.remove(name).unwrap_or_default();
        let image = podman_out(
            ["inspect", "--type=container", "--format={{.Image}}", name],
            &format!("cannot read the image of {name}"),
        )?;
        let user = format!("--user={0}:{0}", Isolation::Container.proxy_id());
        let mut c = podman([
            "run",
            "--rm",
            "--init",
            &format!("--network={name}"),
            "--http-proxy=false",
            "--pull=never",
            "--cap-drop=all",
            "--security-opt=no-new-privileges",
            "--read-only",
            &user,
            image.trim(),
            "timeout",
            &limit.to_string(),
        ]);
        c.args(["bash", "-c", ASK, "-", &address, &PROXY_PORT.to_string()]);
        Ok(c)
    }

    /// Lets Squid read its files in a container without network, with the walls and
    /// mounts of `spec`; `files` are mounted instead of the files at their places.
    /// Returns whether Squid takes them, and its messages
    pub fn squid_check(&self, spec: &Spec, files: &[Bind]) -> Result<(bool, String)> {
        // also this one runs the image of the proxy
        let mut c = podman(spec.isolation.runtime());
        c.args(spec.isolation.start_options());
        c.args([
            "run",
            "--rm",
            "--network=none",
            "--http-proxy=false",
            "--pull=never",
            "--cap-drop=all",
            "--security-opt=no-new-privileges",
            "--read-only",
        ]);
        c.arg(format!("--user={0}:{0}", spec.uid));
        if spec.isolation == Isolation::MicroVm {
            c.arg(format!("--userns=keep-id:uid={0},gid={0}", spec.uid));
            c.args(spec.vm_options());
        }
        for b in &spec.binds {
            let b = files.iter().find(|f| f.target == b.target).unwrap_or(b);
            c.arg(format!("--mount={}", b.option()));
        }
        c.args([
            &spec.image,
            "squid",
            "-k",
            "parse",
            "-f",
            "/config/squid.conf",
        ]);
        let o = sys::capture(c)?;
        Ok((o.code == 0, o.err))
    }

    /// What follows each start of a proxy, before the agent is used
    fn proxy_started(&mut self, o: &Owner, c: &Credentials, prepared: Prepared) -> Result<()> {
        self.wait_proxy(&o.container(PROXY))?;
        self.send_credentials(o, c, prepared)
    }

    // --- commands ---

    pub fn containers_up(&mut self, wanted: &ProxyFiles, c: &Credentials) -> Result<()> {
        let shared = self.is_shared();
        if shared {
            self.offer_shared_image()?;
        }
        // both images first, so that a failed pull changes nothing
        let proxy = self.ready_image(self.image_of(PROXY))?;
        let agent = self.ready_image(self.image_of(AGENT))?;
        if !self.isolation(AGENT)?.has_exec() && image_has_sshd(&agent)? {
            self.ready_login_key()?;
        }
        let mut files = self.still_open(wanted, &self.proxy_owner())?;
        let mut proxy = self.proxy_spec(self.proxy_owner(), proxy, &files, c)?;
        let allowed = self.rt.allow_proxy_restart;
        let renew = !shared || allowed || self.ask_renewal(&proxy, &files)?;
        let own = self.owner();
        // age asks before any change, and before the lock
        let prepared = match self.credential_need(&proxy, &files, renew)? {
            Some(stays) => self.prepare_credentials(&proxy.owner, c, stays)?,
            None => None,
        };
        let network = own.container(AGENT);
        let at = self.network(&own, AGENT)?;
        let agent = self.agent_spec(agent, &at, c)?;
        let mut found = self.containers(&own)?;
        self.rt.agent_ran = found.get(AGENT).is_some_and(|f| f.running);
        // held until the agent runs
        let _lock = match shared {
            true => Some(self.lock_shared()?),
            false => None,
        };
        if shared {
            // another command can have pulled one while this one waited, or have
            // opened or closed the proxy
            let image = image_id(&proxy.reference)?.unwrap_or(proxy.image);
            files = self.still_open(wanted, &proxy.owner)?;
            proxy = self.proxy_spec(proxy.owner, image, &files, c)?;
        }
        // the proxy that the project had before the mode changed
        let own_proxy = found.remove(PROXY);
        let mut old = None;
        if shared {
            old = self.shared_proxy()?;
            if let Some(o) = &old {
                proxy.joined = self.shared_networks(o)?;
            }
        }
        let connected = proxy.joined.iter().any(|(n, _)| *n == network);
        // else the address is still in use, and it is connected below; a proxy that
        // cannot join later takes it, and the own proxy ends before it starts
        let later = proxy.isolation.joins_while_running();
        if !connected && (own_proxy.is_none() || !shared || !later) {
            proxy.joined.push((network.clone(), at.proxy));
        }
        let before = match &old {
            Some(o) => Some(&o.found),
            None if shared => None,
            None => own_proxy.as_ref(),
        };
        let unfit = old.as_ref().and_then(|o| self.unfit(&proxy, o));
        let same = unfit.is_none() && before.is_some_and(|f| proxy.is_up_to_date(f, &files));
        let mut others = match &old {
            Some(o) if !same => self.other_users(o)?,
            _ => Vec::new(),
        };
        if allowed && !others.is_empty() {
            self.say_interrupted(&others);
        }
        if renew || before.is_some_and(Found::is_leftover) {
            others.clear();
        }
        // another agent can have started since the question
        if let Some(why) = unfit.filter(|_| !others.is_empty()) {
            return Err(not_renewed(why, &others));
        }
        self.network(&proxy.owner, PROXY)?;
        let name = proxy.name();
        let make = !same && others.is_empty();
        let mut moved = shared && own_proxy.is_some();
        // an old proxy that stays has no place for other credentials
        let load = make || before.is_some_and(|f| same_logins(&f.credentials, &proxy.credentials));
        if make {
            if !c.is_empty() {
                self.ready_credential_volume(&proxy.owner)?;
            }
            self.ready_proxy_files(&files, &proxy)?;
            // it has the address, and others wait as soon as their old proxy is gone
            if moved && !later {
                self.remove_own_proxy(&own)?;
                moved = false;
            }
            // before the project leaves the shared proxy, so that a failure here
            // costs nothing
            self.create(&proxy, before.is_some())?;
        }
        if !shared {
            self.release_shared(true, None)?;
        }
        if !others.is_empty() {
            self.warn_old_proxy(&others);
        }
        self.ensure_running(&name, before.filter(|_| !make))?;
        match load {
            true => self.proxy_started(&proxy.owner, c, prepared)?,
            false => self.wait_proxy(&name)?,
        }
        if make {
            self.remove_old_volume(&proxy)?;
        }
        if moved {
            self.remove_own_proxy(&own)?;
        }
        let open = before.filter(|_| !make).map_or(files.open, |f| f.open);
        self.warn_open(open);
        self.join(&name, &network, at.proxy)?;
        self.ensure(&agent, found.get(AGENT), false)
    }

    /// Removes the volume of a proxy with another isolation. The new proxy runs, so a
    /// failure is only a warning
    fn remove_old_volume(&mut self, proxy: &Spec) -> Result<()> {
        match self.remove_credential_volumes(&proxy.owner, Some(proxy.isolation)) {
            Err(Error::Fail { msg, .. }) => self.ui.warn(msg, "'podman volume ls' shows it"),
            r => return r,
        }
        Ok(())
    }

    /// Removes the proxy that the project had before it came to the shared one
    fn remove_own_proxy(&mut self, own: &Owner) -> Result<()> {
        self.remove(&own.container(PROXY), None)?;
        self.remove_credential_volumes(own, None)?;
        self.remove_these_networks(own, &[PROXY])
    }

    /// Whether the proxy that up leaves needs the credentials: none when an old one
    /// stays that was made for others, else whether this proxy runs already
    fn credential_need(
        &self,
        spec: &Spec,
        files: &ProxyFiles,
        renew: bool,
    ) -> Result<Option<bool>> {
        let shared = self.is_shared();
        let now = match shared {
            true => self.shared_proxy()?,
            false => None,
        };
        let (others, unfit) = match &now {
            Some(s) => (self.other_users(s)?, self.unfit(spec, s).is_some()),
            None => (Vec::new(), false),
        };
        let found = match shared {
            true => now.map(|s| s.found),
            false => self.containers(&spec.owner)?.remove(PROXY),
        };
        let Some(found) = found else {
            return Ok(Some(false));
        };
        let same = !unfit && spec.is_up_to_date(&found, files);
        let kept = !same && !renew && !found.is_leftover() && !others.is_empty();
        if kept && !same_logins(&found.credentials, &spec.credentials) {
            return Ok(None);
        }
        Ok(Some(found.running && (same || kept)))
    }

    fn ensure_running(&mut self, name: &str, found: Option<&Found>) -> Result<()> {
        if found.is_some_and(|f| f.running) {
            // a signal can have ended the command that started it
            isolation::prove(name)?;
            self.ui.ok(name, "Running", "");
            return Ok(());
        }
        self.start_one(name)
    }

    pub fn containers_start(&mut self, c: &Credentials) -> Result<()> {
        let mut found = self.containers(&self.owner())?;
        let agent = self.container(AGENT);
        let owner = self.proxy_owner();
        let proxy = owner.container(PROXY);
        let own = found.remove(PROXY);
        // the credentials follow the settings, so they must not reach the other proxy
        let other = match self.is_shared() {
            true => own.is_some(),
            false => own.is_none() && self.joined_shared()?.is_some(),
        };
        if other {
            return Err(fail_hint(
                "[proxy] mode has changed since the containers were made",
                format!("run '{} up'", prog()),
            ));
        }
        let find = |app: &App| -> Result<Option<Found>> {
            match app.is_shared() {
                true => Ok(app.shared_proxy()?.map(|s| s.found)),
                false => Ok(app.containers(&owner)?.remove(PROXY)),
            }
        };
        let usable = |f: Option<Found>| match f {
            None => Err(missing(&proxy)),
            Some(f) if f.credentials != c.label() => Err(fail_hint(
                format!("container {proxy} was made for other enabled credentials"),
                format!("run '{} up'", prog()),
            )),
            Some(f) if f.is_leftover() => Err(fail_hint(
                format!("container {proxy} was open for all hosts only until it stopped"),
                format!("run '{} up' for a new one", prog()),
            )),
            Some(f) => Ok(f),
        };
        if self.is_shared() && !found.contains_key(AGENT) {
            return Err(missing(&agent));
        }
        let now = usable(find(self)?)?;
        if !found.contains_key(AGENT) {
            return Err(missing(&agent));
        }
        let of_proxy = match self.is_shared() {
            true => {
                self.shared_proxy()?
                    .ok_or_else(|| missing(&proxy))?
                    .isolation
            }
            false => isolation::isolation_of(&proxy)?,
        };
        let of_agent = isolation::isolation_of(&agent)?;
        for (role, name, made) in [(AGENT, &agent, of_agent), (PROXY, &proxy, of_proxy)] {
            if made != self.isolation(role)? {
                return Err(fail_hint(
                    format!("[{role}] isolation has changed since {name} was made"),
                    format!("run '{} up'", prog()),
                ));
            }
        }
        let prepared = self.prepare_credentials(&owner, c, now.running)?;
        let _lock = match self.is_shared() {
            true => Some(self.lock_shared()?),
            false => None,
        };
        let now = usable(find(self)?)?;
        self.ensure_running(&proxy, Some(&now))?;
        self.proxy_started(&owner, c, prepared)?;
        self.warn_open(now.open);
        let at = self.checked_network(&self.name, AGENT)?;
        self.join(&proxy, &agent, at.proxy)?;
        self.start_one(&agent)
    }

    /// The agent ends first, so that its last requests still reach the proxy
    pub fn containers_stop(&mut self, timeout: Option<u64>) -> Result<()> {
        let found = self.containers(&self.owner())?;
        for role in [AGENT, PROXY] {
            // also one that Podman lists as exited: it can be between two restarts
            if let Some(f) = found.get(role) {
                let name = self.container(role);
                self.stop_one(&name, timeout)?;
                if f.running {
                    self.ui.ok(&name, "Stopped", "");
                }
            }
        }
        self.release_shared(false, timeout)
    }

    pub fn containers_down(&mut self, timeout: Option<u64>) -> Result<()> {
        let owner = self.owner();
        let found = self.containers(&owner)?;
        for role in [AGENT, PROXY] {
            let name = owner.container(role);
            if found.contains_key(role) {
                self.remove(&name, timeout)?;
            }
            self.remove_unchecked(&name)?;
        }
        self.remove_credential_volumes(&owner, None)?;
        self.release_shared(true, timeout)?;
        self.remove_networks(&owner)
    }

    pub fn containers_ps(&mut self) -> Result<()> {
        let form = format!("--format={PS_TABLE}");
        let mut filter = self.filter();
        let shared = self.joined_shared()?.map(|s| s.found);
        if shared.is_some() {
            // Podman joins two labels with "and"
            let names = [self.container(AGENT), self.container(PROXY), shared::name()];
            filter = format!("--filter=name=^({})$", names.join("|").replace('.', "[.]"));
        }
        sys::must(podman(["ps", "-a", &filter, &form]))?;
        let proxy = match shared {
            None => self.containers(&self.owner())?.remove(PROXY),
            shared => shared,
        };
        if let Some(f) = proxy.filter(|f| f.running) {
            self.warn_open(f.open);
        }
        Ok(())
    }

    /// Checks the files of the proxy with Squid, then makes the proxy new. With `kept`,
    /// it has the credentials and the image of the old one
    pub fn proxy_restart(
        &mut self,
        files: &ProxyFiles,
        c: &Credentials,
        kept: Option<Kept>,
    ) -> Result<()> {
        let shared = self.is_shared();
        let owner = self.proxy_owner();
        let name = owner.container(PROXY);
        if !self.containers(&owner)?.contains_key(PROXY) {
            return Err(missing(&name));
        }
        let asked = files.open == Open::UntilStop && kept.is_none();
        let stays = |used: bool| match used || !asked {
            true => Ok(()),
            false => Err(fail_hint(
                "no agent uses the shared proxy, so it would stop at once, and not stay open",
                format!("run '{} up' first", prog()),
            )),
        };
        let image = match &kept {
            Some(_) => {
                let what = format!("cannot read the image of {name}");
                let args = ["inspect", "--type=container", "--format={{.Image}}", &name];
                podman_out(args, &what)?.trim().to_string()
            }
            None => self.ready_image(self.image_of(PROXY))?,
        };
        let mut spec = self.proxy_spec(owner.clone(), image, files, c)?;
        spec.by_id = kept.is_some();
        // the shared proxy runs only with an agent
        let (prepared, lock) = match kept {
            Some(k) => (Some(k.credentials), k.lock),
            None if !shared || self.shared_users()?.0 => {
                (self.prepare_credentials(&owner, c, false)?, None)
            }
            None => {
                stays(false)?;
                (None, None)
            }
        };
        let _lock = match lock {
            None if shared => Some(self.lock_shared()?),
            lock => lock,
        };
        let mut used = true;
        if shared {
            let old = self.shared_proxy()?.ok_or_else(|| missing(&name))?;
            spec.joined = self.shared_networks(&old)?;
            let others;
            (used, others) = self.shared_users()?;
            stays(used)?;
            if !others.is_empty() {
                self.say_interrupted(&others);
            }
        } else {
            let at = self.network(&owner, AGENT)?;
            spec.joined = vec![(owner.container(AGENT), at.proxy)];
        }
        self.network(&owner, PROXY)?;
        if !c.is_empty() {
            self.ready_credential_volume(&owner)?;
        }
        self.ready_proxy_files(files, &spec)?;
        let found = self.containers(&owner)?;
        self.ensure(&spec, found.get(PROXY), true)?;
        if used {
            self.proxy_started(&owner, c, prepared)?;
            self.warn_open(files.open);
            return self.remove_old_volume(&spec);
        }
        self.wait_proxy(&name)?;
        self.remove_old_volume(&spec)?;
        self.stop_one(&name, None)?;
        self.ui.ok(&name, "Stopped", "");
        Ok(())
    }

    /// The container of a service that the project uses, whatever the settings say
    /// now
    pub fn service_container(&self, service: &str) -> Result<String> {
        if service == PROXY
            && !self.containers(&self.owner())?.contains_key(PROXY)
            && (self.is_shared() || self.joined_shared()?.is_some())
        {
            return Ok(shared::name());
        }
        Ok(self.container(service))
    }

    /// Restarts the running proxies that use this CA, of all projects, which keeps the containers and
    /// their volumes in memory; `hint` says what the agents need then. The CA
    /// is replaced already, so a failure is only a warning
    pub fn restart_proxies(&mut self, hint: &str) -> Result<()> {
        if !sys::has("podman") {
            return Ok(());
        }
        let role = format!("--filter=label={ROLE}={PROXY}");
        let ca = format!("--filter=label={CA}={}", ca::dir());
        let args = [
            "ps",
            &role,
            &ca,
            "--filter=status=running",
            "--format={{.Names}}",
        ];
        let o = sys::capture(podman(args))?;
        if o.code != 0 {
            self.ui.warn(
                "cannot list the running proxies; they still use the old CA",
                format!(
                    "when podman works again, run '{} config ca --replace' again",
                    prog()
                ),
            );
            return Ok(());
        }
        for name in o.out.lines() {
            self.restart_proxy(name)?;
        }
        if !o.out.is_empty() {
            self.ui.line(Kind::Skip, "agents", "Unchanged", "", hint);
        }
        Ok(())
    }

    /// Restarts a proxy after its CA was replaced
    pub fn restart_proxy(&mut self, name: &str) -> Result<()> {
        let _lock = match name == shared::name() {
            true => Some(self.lock_shared()?),
            false => None,
        };
        self.ui.working(name, "Restarting", "");
        match isolation::start("restart", name) {
            Ok(()) => self.ui.ok(name, "Restarted", ""),
            Err(Error::Fail { msg, .. }) => self.ui.warn(
                format!("{msg}; until it starts again, it cannot use the new CA"),
                format!("run '{} proxy-restart' in a project that uses it", prog()),
            ),
            Err(e) => return Err(e),
        }
        Ok(())
    }

    /// Runs git in the agent, without input and with the limits of agent_time. When it
    /// takes too long, it has failed, and the error names the command
    pub fn agent_git(&self, args: &[&str]) -> Result<Output> {
        let mut c = podman(["exec", &self.container(AGENT), "git"]);
        c.args(args);
        let limit = agent_time();
        let o = sys::feed_limited(c, Vec::new(), limit, AGENT_OUTPUT)?;
        Ok(o.unwrap_or_else(|| Output {
            code: TIMED_OUT,
            out: String::new(),
            err: format!(
                "'git {}' did not end in the agent within {}s",
                args.join(" "),
                limit.as_secs()
            ),
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spec() -> Spec {
        Spec {
            owner: Owner {
                name: "d".into(),
                root: "/d".into(),
                files: "/d/sbx-local".into(),
            },
            role: AGENT,
            isolation: Isolation::Container,
            vm: (2, 4096),
            image: "id".into(),
            reference: "r:1".into(),
            by_id: false,
            uid: 1000,
            keep_id: true,
            networks: vec![("d.agent".into(), Some(Ipv4Addr::new(10, 89, 1, 3)))],
            joined: Vec::new(),
            memory: &[],
            env: vec![("A".into(), "b c".into())],
            binds: Vec::new(),
            volume: None,
            credentials: String::new(),
            open: Open::No,
            contents: String::new(),
            workdir: String::new(),
            stop_timeout: 10,
            health: None,
            command: vec!["sleep".into(), "infinity".into()],
            late: Vec::new(),
        }
    }

    const GOOD: &str = r#"[{"Image":"id","OCIRuntime":"crun","EffectiveCaps":null,"BoundingCaps":[],"Config":{"User":"1000:1000"},"Mounts":[],
        "NetworkSettings":{"Networks":{"d.agent":{}}},"HostConfig":{"NetworkMode":"bridge","Privileged":false,"PidMode":"private","IpcMode":"shareable","UsernsMode":"private","Devices":[],"ReadonlyRootfs":false,
        "SecurityOpt":["no-new-privileges"]}}]"#;

    #[test]
    fn a_mount_is_one_csv_record() {
        let b = |source: &str, mode: &str| {
            Bind {
                source: source.into(),
                target: "/t".into(),
                mode: mode.into(),
            }
            .option()
        };
        assert_eq!(b("/a:b", ""), "type=bind,source=/a:b,target=/t");
        assert_eq!(
            b("/a", "ro,Z"),
            "type=bind,source=/a,target=/t,ro,relabel=private"
        );
        assert_eq!(
            b("/a,ro\"x", ""),
            "type=bind,\"source=/a,ro\"\"x\",target=/t"
        );
    }

    #[test]
    fn every_setting_changes_the_hash() {
        let first = spec().hash();
        assert_eq!(first, spec().hash());
        let changes: [fn(&mut Spec); 9] = [
            |s| s.isolation = Isolation::GVisor,
            |s| s.contents = "other".into(),
            |s| s.networks[0].1 = None,
            |s| s.keep_id = false,
            |s| s.image = "other".into(),
            |s| s.workdir = "/workspaces/a".into(),
            |s| s.command = vec!["sleep".into()],
            |s| s.memory = &["/tmp"],
            |s| {
                s.binds.push(Bind {
                    source: "/a".into(),
                    target: "/b".into(),
                    mode: String::new(),
                })
            },
        ];
        for (n, change) in changes.iter().enumerate() {
            let mut s = spec();
            change(&mut s);
            assert_ne!(first, s.hash(), "change {n}");
        }
        // the name of the image alone starts no new container
        let mut s = spec();
        s.reference = "r:2".into();
        assert_eq!(first, s.hash());
        // nor does a word that must not cost the agent its files
        s.late.push(RELATIVE.into());
        assert_eq!(first, s.hash());
        // nor does another agent that uses the proxy
        s.joined
            .push(("e.agent".into(), Ipv4Addr::new(10, 89, 2, 2)));
        assert_eq!(first, s.hash());
        let two = GOOD.replace(r#""d.agent":{}"#, r#""d.agent":{},"e.agent":{}"#);
        assert!(broken_walls(&s, &two).is_empty());
        assert_eq!(broken_walls(&s, GOOD), ["its networks are 'd.agent'"]);
    }

    #[test]
    fn every_missing_wall_is_found() {
        assert!(broken_walls(&spec(), GOOD).is_empty());
        for (from, to, want) in [
            (r#""id""#, r#""x""#, "it has another image"),
            ("crun", "runsc", "its runtime is 'runsc'"),
            (
                "null",
                r#"["CAP_KILL"]"#,
                "it has the capabilities CAP_KILL",
            ),
            (
                r#""PidMode":"private""#,
                r#""PidMode":"host""#,
                "it shares the processes or the memory of the host",
            ),
            (
                r#""UsernsMode":"private""#,
                r#""UsernsMode":"""#,
                "its users are mapped in another way",
            ),
            (
                r#""Devices":[]"#,
                r#""Devices":[{"PathOnHost":"/dev/kvm"}]"#,
                "it has devices of the host",
            ),
            (
                r#""Mounts":[]"#,
                r#""Mounts":[{"Type":"bind","Source":"/etc","Destination":"/x","RW":true}]"#,
                "it mounts /etc at /x",
            ),
            (
                r#""BoundingCaps":[]"#,
                r#""BoundingCaps":["CAP_CHOWN"]"#,
                "it has the capabilities CAP_CHOWN",
            ),
            (r#""bridge""#, r#""host""#, "its network mode is host"),
            (
                r#""d.agent":{}"#,
                r#""d.agent":{},"podman":{}"#,
                "its networks are 'd.agent, podman'",
            ),
            (
                r#""Privileged":false"#,
                r#""Privileged":true"#,
                "it is privileged",
            ),
            (
                "no-new-privileges",
                "label=disable",
                "it can gain privileges",
            ),
            ("1000:1000", "0:0", "its user is '0:0', not 1000:1000"),
        ] {
            assert_eq!(broken_walls(&spec(), &GOOD.replace(from, to)), [want]);
        }
        // Podman made a normal container instead
        let mut s = spec();
        s.isolation = Isolation::GVisor;
        assert_eq!(broken_walls(&s, GOOD), ["its runtime is 'crun'"]);
        s = spec();
        s.memory = &["/tmp"];
        assert_eq!(broken_walls(&s, GOOD), ["its root file system is writable"]);
        // the mounts that were asked for, and an empty volume of the image
        s = spec();
        s.binds.push(Bind {
            source: "/etc".into(),
            target: "/x".into(),
            mode: String::new(),
        });
        let volume = "a".repeat(64);
        let mounts = format!(
            r#""Mounts":[{{"Type":"bind","Source":"/etc","Destination":"/x","RW":true}},
            {{"Type":"volume","Name":"{volume}","Source":"/s","Destination":"/v","RW":true}}]"#
        );
        let text = GOOD.replace(r#""Mounts":[]"#, &mounts);
        assert!(broken_walls(&s, &text).is_empty());
        assert_eq!(broken_walls(&spec(), &text), ["it mounts /etc at /x"]);
        s.binds[0].mode = "ro,Z".into();
        assert_eq!(broken_walls(&s, &text), ["it can write /x"]);
        s.binds[0].mode = String::new();
        let named = text.replace(&volume, "secrets");
        assert_eq!(broken_walls(&s, &named), ["it mounts /s at /v"]);
        for bad in ["", "[]", "{}"] {
            assert_eq!(broken_walls(&spec(), bad).len(), 1, "{bad}");
        }
    }

    #[test]
    fn pull_policies_have_an_age() {
        assert_eq!(pull_age("daily"), Some(86_400));
        assert_eq!(pull_age("weekly"), Some(604_800));
        assert_eq!(pull_age("every_1d2h30m"), Some(95_400));
        assert_eq!(pull_age("every_500ms"), Some(0));
        for p in ["always", "missing", "never"] {
            assert_eq!(pull_age(p), None, "{p}");
        }
    }
}
