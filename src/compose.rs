//! Compose: the environment and the files of a run (RS-04, RS-05, BI-03), and
//! the checks of its merged config (IV of docs/spec-layout-v2.md)

use std::collections::HashMap;
use std::process::Command;
use std::sync::OnceLock;

use serde::Deserialize;
use serde_json::{Map, Value, json};

use crate::app::{App, prog};
use crate::broker;
use crate::config;
use crate::error::{Result, fail, fail_hint};
use crate::images::{Mode, Step};
use crate::sys::{self, env, overlaps, re, real};
use crate::ui::Message;

const INVARIANT_FIX: &str = "fix the compose files in sbx-local/";

/// The part of the merged config that sbxctr reads
#[derive(Deserialize)]
pub struct Config {
    #[serde(default)]
    pub services: HashMap<String, Service>,
}

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Service {
    pub image: Option<String>,
    network_mode: Option<String>,
    cap_drop: Option<Vec<String>>,
    cap_add: Option<Vec<String>>,
    volumes: Option<Vec<Volume>>,
}

#[derive(Deserialize, Default)]
#[serde(default)]
struct Volume {
    r#type: String,
    source: Option<String>,
    target: String,
}

/// The socket of the running Podman machine as DOCKER_HOST (macOS); untested on
/// macOS (MAC-06)
pub fn machine_socket() -> Result<String> {
    if !sys::has("podman") {
        return Err(fail("podman not found"));
    }
    // the lookup of the containers and Compose both need it
    static SOCKET: OnceLock<String> = OnceLock::new();
    if let Some(s) = SOCKET.get() {
        return Ok(s.clone());
    }
    let inspect = |form: &str| -> Result<String> {
        let mut cmd = Command::new("podman");
        cmd.args(["machine", "inspect", "--format", form]);
        let o = sys::capture(cmd)?;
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
    Ok(SOCKET.get_or_init(|| format!("unix://{sock}")).clone())
}

/// The files of COMPOSE_FILE in the order of RS-04
pub fn file_names(broker: bool) -> Vec<&'static str> {
    let mut v = vec!["compose.yaml", "compose.podman.yaml"];
    if broker {
        v.push("compose.broker.yaml");
    }
    v.push("compose.mounts.yaml");
    v
}

/// Compose interpolates $ in the generated files as well
pub fn escape(s: &str) -> String {
    s.replace('$', "$$")
}

/// The last line that Compose wrote
fn last_line(err: &str) -> &str {
    let end = err.trim_end_matches('\n');
    end.rsplit('\n').next().unwrap_or_default()
}

/// Runs a docker-compose config that prints JSON; its error is the last line of
/// Compose
pub fn run_config(cmd: Command) -> Result<Result<Config, String>> {
    let o = sys::capture(cmd)?;
    if o.code != 0 {
        return Ok(Err(last_line(&o.err).into()));
    }
    Ok(serde_json::from_str(&o.out).map_err(|e| format!("unexpected output: {e}")))
}

/// The last line that Compose wrote, behind the text of the error (IV-05)
fn config_error(last: String) -> Message {
    let sep = if last.is_empty() { "" } else { ": " };
    (
        format!("docker-compose config failed{sep}{last}"),
        format!(
            "sbx-base/ may be older than this sbxctr; run '{} update --base'",
            prog()
        ),
    )
}

impl App {
    /// docker-compose with the environment of this run
    pub fn compose<const N: usize>(&self, args: [&str; N]) -> Command {
        let mut c = Command::new("docker-compose");
        c.args(args);
        self.with_env(&mut c);
        c
    }

    pub fn with_env(&self, c: &mut Command) {
        c.env_remove("COMPOSE_PROJECT_NAME").envs(&self.rt.env);
    }

    fn set_env(&mut self, name: &str, value: impl Into<String>) {
        self.rt.env.insert(name.into(), value.into());
    }

    /// The absolute path of the file that applies for base file `name`
    pub fn resolve_abs(&self, name: &str) -> Result<String> {
        Ok(format!("{}/{}", self.root, self.resolve(name)?))
    }

    /// The first file that `compose_env` needs and cannot resolve (RS-03)
    pub fn missing_compose_file(&self) -> Option<Message> {
        let mut names = file_names(self.rt.broker);
        names.push("squid.conf");
        let missing = names
            .into_iter()
            .find(|f| self.find_effective(f).is_none())?;
        Some(self.missing_file(missing))
    }

    /// Sets what the compose files interpolate without an engine: the names, the
    /// effective files with the generated override last, and the images (IM-08)
    pub fn compose_env(&mut self) -> Result<()> {
        let name = self.name.clone();
        self.set_env("SBXI_NAME", name);
        self.set_env("AGENT_UID", "1000");
        self.set_env("AGENT_GID", "1000");
        let mut files = Vec::new();
        for f in file_names(self.rt.broker) {
            files.push(self.resolve_abs(f)?);
        }
        if self.rt.images.is_empty() {
            self.resolve_images(Mode::Lax)?;
        }
        files.extend(self.write_override()?);
        self.set_env("COMPOSE_FILE", files.join(":"));
        for i in self.rt.images.clone() {
            self.set_env(&i.var(), i.image);
        }
        let squid = self.resolve_abs("squid.conf")?;
        self.set_env("SBX_SQUID_CONF", squid);
        Ok(())
    }

    /// Sets DOCKER_HOST to the socket of Podman, so that Compose talks to it;
    /// with `start` the socket service is started first
    pub fn podman_host(&mut self, start: bool) -> Result<()> {
        let host = if sys::is_mac() {
            machine_socket()?
        } else {
            let run = env("XDG_RUNTIME_DIR").ok_or_else(|| fail("XDG_RUNTIME_DIR is not set"))?;
            if start {
                let mut c = Command::new("systemctl");
                c.args(["--user", "start", "podman.socket"]);
                sys::must(c)?;
            }
            format!("unix://{run}/podman/podman.sock")
        };
        self.set_env("DOCKER_HOST", host);
        Ok(())
    }

    pub fn export_compose_env(&mut self, start_socket: bool) -> Result<()> {
        self.compose_env()?;
        // BI-03: the classic builder uses Podman's build API and local images
        self.set_env("DOCKER_BUILDKIT", "0");
        if self.rt.broker {
            self.rt.env.extend(self.rt.settings.env());
        }
        self.podman_host(start_socket)
    }

    /// BI-03: writes the Compose override of the services to a temp folder that
    /// is removed at the end: image, pull_policy, and build of each service, and
    /// working_dir of the agent when set; the broker only when it is on. JSON is
    /// valid YAML. stop, down, and ps must work on a broken setup, so that a
    /// running broker can be stopped: they warn and run without the override
    pub fn write_override(&mut self) -> Result<Option<String>> {
        let mut services = Map::new();
        for i in self.active_images() {
            let mut s = json!({"image": escape(&i.image), "pull_policy": escape(&i.pull)});
            if i.step == Step::Build {
                s["build"] =
                    json!({"context": escape(&i.context), "dockerfile": escape(&i.dockerfile)});
                if i.name == "agent" {
                    // O33: BASE_IMAGE only when set
                    let mut args = json!({"AGENT_UID": "1000", "AGENT_GID": "1000"});
                    if let Some(b) = self.get("agent", "base_image") {
                        args["BASE_IMAGE"] = escape(&b).into();
                    }
                    s["build"]["args"] = args;
                }
            }
            if i.name == "agent" && !self.rt.working_dir.is_empty() {
                s["working_dir"] = escape(&self.rt.working_dir).into();
            }
            services.insert(i.name.into(), s);
        }
        let text = format!(
            "{:#}\n",
            Value::from(Map::from_iter([("services".into(), services.into())]))
        );
        let tmp = std::env::temp_dir().to_string_lossy().into_owned();
        let failed = match sys::temp_dir("sbxctr.").tempdir() {
            Err(_) => (
                "cannot create a temp folder for the compose override".to_string(),
                format!("check that you can write to {tmp}"),
            ),
            Ok(dir) => {
                let file = dir
                    .path()
                    .join("compose.override.yaml")
                    .to_string_lossy()
                    .into_owned();
                if std::fs::write(&file, text).is_ok() {
                    self.rt.override_dir = Some(dir);
                    return Ok(Some(file));
                }
                (
                    format!("cannot write {file}"),
                    "check the free space of its folder".into(),
                )
            }
        };
        if !self.rt.lax {
            return Err(failed.into());
        }
        self.ui.warn(
            format!("{}; running without the image override", failed.0),
            failed.1,
        );
        Ok(None)
    }

    /// IV-05: the merged Compose config, or its error with the hint. `placeholders`
    /// stands in for the values of the broker (IV-06)
    fn config(&self, placeholders: bool) -> Result<Result<Config, Message>> {
        let mut cmd = self.compose(["config", "--format", "json"]);
        if placeholders {
            cmd.envs(broker::Settings::default().env());
        }
        Ok(run_config(cmd)?.map_err(config_error))
    }

    /// The image reference of a service in the merged config
    pub fn compose_image(&self, service: &str) -> Result<String> {
        let mut c = self.config(false)??;
        Ok(c.services
            .remove(service)
            .and_then(|s| s.image)
            .unwrap_or_default())
    }

    /// IV-01, IV-02: the invariants that the merged config breaks, or the error of
    /// docker-compose config. Also finds a mounted Git config (WS-08)
    pub fn check_invariants(&mut self, placeholders: bool) -> Result<Result<Vec<String>, Message>> {
        let mut config = match self.config(placeholders || !self.rt.broker)? {
            Ok(c) => c,
            Err(e) => return Ok(Err(e)),
        };
        let agent = config.services.remove("agent").unwrap_or_default();
        self.rt.git_mount = git_mount(&agent);
        let user = config::user_config_path();
        // the user config holds the same keys as sbxctr.toml; it may not exist
        let protected = [
            self.base_dir(),
            self.local_dir(),
            self.project_file(),
            sys::parent(&user),
            user,
        ]
        .map(|p| real(&p));
        Ok(Ok(broken_invariants(&agent, &protected)))
    }

    /// The failed invariants as problems, each with the fix
    pub fn invariant_problems(texts: Vec<String>) -> Vec<Message> {
        texts
            .into_iter()
            .map(|t| (t, INVARIANT_FIX.to_string()))
            .collect()
    }

    /// IV-03, IV-04: up refuses on a failed invariant, or warns with --unsafe
    pub fn up_invariants(&mut self, allow: bool) -> Result<()> {
        let texts = self.check_invariants(false)??;
        if texts.is_empty() {
            return Ok(());
        }
        let texts = texts
            .into_iter()
            .map(|t| format!("invariant: {t}"))
            .collect();
        let mut problems = Self::invariant_problems(texts);
        if allow {
            self.ui.warn_hold();
            for (msg, hint) in problems {
                self.ui.warn(msg, hint);
            }
            self.ui.warn(
                "--unsafe: starting despite failed invariant checks",
                format!(
                    "fix the listed checks, then run '{} up' without --unsafe",
                    prog()
                ),
            );
            self.ui.warn_flush();
            return Ok(());
        }
        // the hint never names --unsafe, which only the help does
        problems.push(("refusing to start".into(), INVARIANT_FIX.into()));
        self.ui.problems(&problems)
    }
}

/// WS-08: the first host file or folder mounted at the agent's home folder
/// itself, or at its Git config or below that; a volume or a tmpfs holds no file
/// of the user, so it does not count
fn git_mount(agent: &Service) -> Option<String> {
    let at = re!(r"^/home/vscode(/\.config|/(\.gitconfig|\.config/git)(/.*)?)?$");
    agent
        .volumes
        .iter()
        .flatten()
        .find(|v| v.r#type == "bind" && at.is_match(v.target.trim_end_matches('/')))
        .and_then(|v| v.source.clone())
}

fn broken_invariants(agent: &Service, protected: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    let mode = agent.network_mode.as_deref().unwrap_or_default();
    if mode != "none" {
        out.push(format!("agent network_mode is '{mode}', not none"));
    }
    if !agent.cap_drop.iter().flatten().any(|c| c == "ALL") {
        out.push("agent cap_drop does not contain ALL".into());
    }
    // AD-75: an added capability would undo cap_drop ALL, so cap_add stays empty
    if let Some(caps) = agent.cap_add.as_ref().filter(|c| !c.is_empty()) {
        out.push(format!("agent cap_add adds {}", caps.join(", ")));
    }
    let sources = agent
        .volumes
        .iter()
        .flatten()
        .filter(|v| v.r#type == "bind");
    for src in sources
        .filter_map(|v| v.source.as_deref())
        .filter(|s| !s.is_empty())
    {
        let r = real(src);
        // a source inside a protected path, or one that contains it (.., /)
        if protected.iter().any(|p| overlaps(&r, p)) {
            out.push(format!(
                "agent mounts {src}, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config"
            ));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn agent(text: &str) -> Service {
        serde_json::from_str(text).unwrap()
    }

    fn protected() -> Vec<String> {
        vec![
            "/p/sbx-base".into(),
            "/p/sbx-local".into(),
            "/p/sbxctr.toml".into(),
        ]
    }

    #[test]
    fn a_hardened_agent_breaks_nothing() {
        let a = agent(
            r#"{"network_mode":"none","cap_drop":["ALL"],"cap_add":null,"volumes":[
              {"type":"bind","source":"/p/mnt-home/a","target":"/home/vscode/a"},
              {"type":"volume","source":"/p/sbx-base","target":"/x"}]}"#,
        );
        assert!(broken_invariants(&a, &protected()).is_empty());
        assert_eq!(git_mount(&a), None);
    }

    #[test]
    fn every_broken_invariant_is_found() {
        let a = agent(r#"{"cap_drop":["NET_RAW"],"cap_add":["A","B"]}"#);
        assert_eq!(
            broken_invariants(&a, &protected()),
            [
                "agent network_mode is '', not none",
                "agent cap_drop does not contain ALL",
                "agent cap_add adds A, B"
            ]
        );
        for src in [
            "/",
            "/p",
            "/p/sbx-base/",
            "/p/sbx-local/x",
            "/p/mnt-home/../sbxctr.toml",
        ] {
            let a = agent(&format!(
                r#"{{"network_mode":"none","cap_drop":["ALL"],"volumes":[{{"type":"bind","source":"{src}","target":"/x"}}]}}"#
            ));
            assert_eq!(broken_invariants(&a, &protected()).len(), 1, "{src}");
        }
    }

    #[test]
    fn a_mounted_git_config_is_found() {
        for (target, found) in [
            ("/home/vscode/", true),
            ("/home/vscode/.config", true),
            ("/home/vscode/.config/git/config", true),
            ("/home/vscode/.gitconfig", true),
            ("/home/vscode/.config/gh", false),
        ] {
            let a = agent(&format!(
                r#"{{"volumes":[{{"type":"bind","source":"/s","target":"{target}"}}]}}"#
            ));
            assert_eq!(git_mount(&a).is_some(), found, "{target}");
        }
    }

    #[test]
    fn the_config_error_shows_the_last_line() {
        assert_eq!(
            config_error(last_line("a\nb\n").into()).0,
            "docker-compose config failed: b"
        );
        assert_eq!(
            config_error(last_line("").into()).0,
            "docker-compose config failed"
        );
    }
}
