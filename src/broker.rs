//! The token broker: its settings (CFG-10, CFG-11, CFG-21), its state and
//! waits (CMD-31, CMD-32), and the transfer of the key (KEY-03)

use std::os::unix::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use rustix::process::{Pid, Signal, kill_process};
use serde_json::{Map, Value};

use crate::app::{App, prog};
use crate::cli::BrokerRun;
use crate::config::user_config_path;
use crate::error::{Error, Result, fail, fail_hint};
use crate::sys::{self, re};
use crate::ui::{Kind, Message, outln};

/// The broker values that compose.broker.yaml interpolates, and those of the key
/// load. The default holds placeholders for commands that start no broker, so
/// the file still interpolates
pub struct Settings {
    client_id: String,
    installation_id: String,
    pub repos: String,
    perms: String,
    refresh: u64,
    max_runtime: String,
    revoke_grace: u64,
    key_timeout: u64,
    key_file: String,
    identity: Option<String>,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            client_id: "-".into(),
            installation_id: "0".into(),
            repos: "-".into(),
            perms: "{}".into(),
            refresh: 2700,
            max_runtime: "4h".into(),
            revoke_grace: 600,
            key_timeout: 120,
            key_file: String::new(),
            identity: None,
        }
    }
}

impl Settings {
    pub fn env(&self) -> Vec<(String, String)> {
        [
            ("SBXI_GH_APPS_CLIENT_ID", self.client_id.clone()),
            ("SBXI_GH_APPS_INSTALLATION_ID", self.installation_id.clone()),
            ("SBXI_GH_APPS_TOKEN_REPOS", self.repos.clone()),
            ("SBXI_GH_APPS_TOKEN_PERMS_JSON", self.perms.clone()),
            ("SBXI_BROKER_REFRESH", self.refresh.to_string()),
            ("SBXI_BROKER_MAX_RUNTIME", self.max_runtime.clone()),
            ("SBXI_BROKER_KEY_TIMEOUT", self.key_timeout.to_string()),
            ("SBXI_BROKER_REVOKE_GRACE", self.revoke_grace.to_string()),
        ]
        .map(|(k, v)| (k.to_string(), v))
        .into()
    }
}

/// The permissions JSON for a list of name:level pairs
fn parse_perms(list: &str) -> Result<String, Message> {
    let mut perms = Map::new();
    if list.split(',').any(str::is_empty) {
        return Err((
            format!("gh_apps_token_perms '{list}' has an empty entry"),
            "use name:level pairs separated by ','".into(),
        ));
    }
    for item in list.split(',') {
        let Some(c) = re!("^([a-z_]+):(read|write|admin)$").captures(item) else {
            return Err((
                format!("gh_apps_token_perms entry '{item}' is invalid"),
                "use name:level with level read, write, or admin".into(),
            ));
        };
        if perms.insert(c[1].into(), c[2].into()).is_some() {
            return Err((
                format!("gh_apps_token_perms lists '{}' twice", &c[1]),
                "remove one of them".into(),
            ));
        }
    }
    Ok(Value::from(perms).to_string())
}

/// The number in `v`, when it is a whole number from `min` to `max`
pub fn in_range(v: &str, min: u64, max: u64) -> Option<u64> {
    if !re!("^[0-9]+$").is_match(v) {
        return None;
    }
    v.parse().ok().filter(|n| (min..=max).contains(n))
}

fn seconds(problems: &mut Vec<Message>, key: &str, v: &str, min: u64, max: u64) -> Option<u64> {
    let n = in_range(v, min, max);
    if n.is_none() {
        problems.push((
            format!("{key} '{v}' is invalid"),
            format!("use a number of seconds from {min} to {max}"),
        ));
    }
    n
}

/// What `check_settings` checks besides the proxy
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Preflight {
    No,
    /// Without squid.conf, a base file that update --rebuild swaps first
    Host,
    Full,
}

fn readable(p: &str) -> bool {
    sys::is_file(p) && sys::is_readable(p)
}

impl App {
    /// Whether the broker is on; another value than on or off is an error
    pub fn broker_is_on(&self) -> Result<bool, Message> {
        match self.setting("broker", "enabled").as_str() {
            "on" => Ok(true),
            "off" => Ok(false),
            v => Err((
                format!("[broker] enabled is '{v}'"),
                "use \"on\" or \"off\"".into(),
            )),
        }
    }

    /// The one check of the settings, used by up, start, broker-restart,
    /// broker-check, and config validate. Reports every problem and returns
    /// whether there was none; an invalid value is replaced by its default
    pub fn check_settings(
        &mut self,
        proxy: bool,
        broker: Option<Preflight>,
        run: &BrokerRun,
    ) -> Result<bool> {
        let mut problems = Vec::new();
        if proxy {
            let v = self.setting("proxy", "proxy_timeout");
            self.rt.proxy_timeout =
                seconds(&mut problems, "proxy_timeout", &v, 10, 600).unwrap_or(60);
        }
        if let Some(preflight) = broker {
            self.rt.settings = self.broker_settings(run, &mut problems);
            if preflight != Preflight::No {
                self.broker_preflight(preflight, &mut problems)?;
            }
        }
        if self.ui.report {
            for (msg, hint) in &problems {
                self.ui.line(Kind::Err, "settings", "Error", msg, hint);
            }
        } else if !problems.is_empty() {
            self.ui.end_before_error();
            self.ui.errors(&problems);
        }
        Ok(problems.is_empty())
    }

    fn broker_settings(&self, run: &BrokerRun, problems: &mut Vec<Message>) -> Settings {
        let key = |k: &str| self.setting("broker", k);
        let place = format!("set it in [broker] of {}", user_config_path());
        let mut s = Settings {
            client_id: key("gh_apps_client_id"),
            ..Settings::default()
        };
        if s.client_id.is_empty() {
            problems.push(("gh_apps_client_id is not set".into(), place.clone()));
        }
        s.installation_id = key("gh_apps_installation_id");
        if !re!("^[0-9]+$").is_match(&s.installation_id) {
            let msg = format!(
                "gh_apps_installation_id '{}' is not a number",
                s.installation_id
            );
            problems.push((msg, place));
        }
        s.repos = key("gh_apps_token_repos");
        // CFG-10, AD-80: required, so a token never covers repos nobody chose
        if s.repos.is_empty() {
            problems.push((
                "[broker] gh_apps_token_repos is not set".into(),
                "list the repos the token may use, for example gh_apps_token_repos = \"repo1,repo2\" under [broker] in sbxctr.toml".into(),
            ));
        } else if !s
            .repos
            .split(',')
            .all(|r| re!("^[A-Za-z0-9._-]+$").is_match(r) && r != "." && r != "..")
        {
            problems.push((
                format!("gh_apps_token_repos '{}' is invalid", s.repos),
                "use repo names separated by ','".into(),
            ));
        }
        match parse_perms(&key("gh_apps_token_perms")) {
            Ok(p) => s.perms = p,
            Err(e) => problems.push(e),
        }
        let refresh = seconds(
            problems,
            "broker_refresh",
            &key("broker_refresh"),
            300,
            3300,
        );
        s.refresh = refresh.unwrap_or(s.refresh);
        s.max_runtime = run
            .max_runtime
            .clone()
            .unwrap_or_else(|| key("broker_max_runtime"));
        if !valid_runtime(&s.max_runtime) {
            problems.push((
                format!("broker_max_runtime '{}' is invalid", s.max_runtime),
                "use a nonzero number with optional s, m, h, or d, or 0 for no limit".into(),
            ));
        }
        // the upper bound depends on broker_refresh; skip it when that is invalid
        if let Some(refresh) = refresh {
            let v = run
                .revoke_grace
                .clone()
                .unwrap_or_else(|| key("broker_revoke_grace"));
            // broker_refresh is at most 3300, so this is at least 240
            let max = 3600 - refresh - 60;
            match in_range(&v, 60, max) {
                Some(n) => s.revoke_grace = n,
                None => problems.push((
                    format!("broker_revoke_grace '{v}' is invalid"),
                    format!("use whole seconds from 60 to {max} (3600 - broker_refresh - 60, with broker_refresh {refresh})"),
                )),
            }
        }
        let v = key("broker_key_timeout");
        s.key_timeout = seconds(problems, "broker_key_timeout", &v, 10, 600).unwrap_or(120);
        s.key_file = key("gh_apps_key_file");
        s.identity = self.get("broker", "age_identity");
        s
    }

    /// Checks before up, start, and broker-restart (CFG-21, PRX-07)
    fn broker_preflight(&self, preflight: Preflight, problems: &mut Vec<Message>) -> Result<()> {
        let s = &self.rt.settings;
        if preflight == Preflight::Full {
            let update = self.update_base();
            match self.find_effective("squid.conf") {
                None => {
                    let msg = "squid.conf missing in sbx-base/ and sbx-local/";
                    problems.push((msg.into(), update));
                }
                Some(f) => {
                    let text = sys::read(&format!("{}/{f}", self.root))?;
                    let hint = match f.starts_with("sbx-local/") {
                        true => format!(
                            "add the listener of the base file; see '{} diff squid.conf'",
                            prog()
                        ),
                        false => update,
                    };
                    if !text
                        .lines()
                        .any(|l| l.starts_with("http_port 127.0.0.1:3129 name=broker"))
                    {
                        problems.push((
                            format!(
                                "{f} has no broker listener (http_port 127.0.0.1:3129 name=broker)"
                            ),
                            hint,
                        ));
                    }
                }
            }
        }
        if !readable(&s.key_file) {
            problems.push((
                format!("key file {} is not a readable file", s.key_file),
                "set gh_apps_key_file in [broker] (see docs/github-app-setup.md)".into(),
            ));
        }
        if let Some(i) = s.identity.as_ref().filter(|i| !readable(i)) {
            problems.push((
                format!("age identity {i} is not a readable file"),
                "check age_identity in [broker]".into(),
            ));
        }
        if !sys::has("age") {
            problems.push((
                "age not found".into(),
                "install it to decrypt the GitHub App key".into(),
            ));
        }
        // a FIFO would block here
        if let Some(i) = s.identity.as_ref().filter(|i| readable(i))
            && sys::read(i).is_ok_and(|t| t.contains("AGE-PLUGIN-YUBIKEY"))
            && !sys::has("age-plugin-yubikey")
        {
            problems.push((
                format!("age-plugin-yubikey not found; {i} needs it to decrypt the GitHub App key"),
                "install age-plugin-yubikey".into(),
            ));
        }
        Ok(())
    }
}

/// CFG-11: 0, or a nonzero number with an optional unit
fn valid_runtime(v: &str) -> bool {
    v == "0" || re!("^[0-9]+[smhd]?$").is_match(v) && !re!("^0+[smhd]?$").is_match(v)
}

// --- state and waits ---

/// Reads the state file, the socket, and broker-health in one exec: "<file
/// state> <socket 0|1> <health 0|1>"; a missing state file counts as init
const PROBE: &str = "s=$(cat /tmp/broker/state 2>/dev/null) || s=init; k=0; [ -S /run/broker/token.sock ] && k=1; h=1; broker-health >/dev/null 2>&1 && h=0; echo \"$s $k $h\"";

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum State {
    /// No running container
    None,
    Init,
    Waiting,
    Minting,
    Serving,
    Stale,
}

impl State {
    fn text(self) -> &'static str {
        match self {
            State::None => "none",
            State::Init => "init",
            State::Waiting => "waiting",
            State::Minting => "minting",
            State::Serving => "serving",
            State::Stale => "stale",
        }
    }

    /// The state for an answer of the probe, or the unknown word
    fn read(out: &str) -> Result<State, String> {
        let mut f = out.split_whitespace();
        let (word, sock, health) = (f.next().unwrap_or(""), f.next(), f.next());
        Ok(match word {
            "init" => State::Init,
            "waiting" => State::Waiting,
            "minting" => State::Minting,
            "serving" if sock != Some("1") => State::Minting,
            "serving" if health == Some("0") => State::Serving,
            "serving" => State::Stale,
            _ => return Err(word.into()),
        })
    }
}

/// The two processes of the key transfer: age and the loader in the broker.
/// Their only link is a pipe, so the key is never in a file
struct Transfer {
    children: Vec<Child>,
}

impl Transfer {
    /// The number of processes that still run, and whether an ended one failed
    fn poll(&mut self) -> (usize, bool) {
        let (mut left, mut failed) = (0, false);
        for c in &mut self.children {
            match c.try_wait() {
                Ok(None) => left += 1,
                Ok(Some(s)) => failed |= !s.success(),
                Err(_) => failed = true,
            }
        }
        (left, failed)
    }

    fn terminate(&mut self) {
        for c in &mut self.children {
            // a child that was waited for has no PID to signal any more
            if let (Ok(None), Some(pid)) = (c.try_wait(), Pid::from_raw(c.id() as i32)) {
                let _ = kill_process(pid, Signal::TERM);
            }
        }
    }

    /// Up to 2 s of grace after `terminate`, then KILL for what still runs
    fn end(&mut self) {
        let start = Instant::now();
        while self.poll().0 > 0 && start.elapsed() < Duration::from_secs(2) {
            std::thread::sleep(Duration::from_millis(50));
        }
        for c in &mut self.children {
            if let Ok(None) = c.try_wait() {
                let _ = c.kill();
            }
            let _ = c.wait();
        }
    }
}

impl App {
    /// The hint text of a broker error
    fn broker_logs(&self) -> String {
        format!("see 'podman logs {}.broker'", self.name)
    }

    /// The state of the broker. A failed probe of a running broker is tried three
    /// times
    fn broker_state(&self) -> Result<State> {
        for i in 1..=3 {
            let mut probe = self.compose(["exec", "-T", "broker", "sh", "-c", PROBE]);
            probe.stdin(Stdio::null());
            let o = sys::capture(probe)?;
            if o.code == 0 {
                return State::read(&o.out).map_err(|w| {
                    fail_hint(
                        format!("the broker reports the unknown state '{w}'"),
                        self.broker_logs(),
                    )
                });
            }
            // an empty answer means no running container; a failing ps is an error
            if self.container_id("broker")?.is_some_and(|id| id.is_empty()) {
                return Ok(State::None);
            }
            if i < 3 {
                sys::sleep(1)?;
            }
        }
        Err(fail_hint(
            "cannot read the broker state",
            format!(
                "{}; is podman.socket active (systemctl --user start podman.socket)?",
                self.broker_logs()
            ),
        ))
    }

    /// The ID of the running container of a service, empty without one; none when
    /// Compose fails
    pub fn container_id(&self, service: &str) -> Result<Option<String>> {
        let mut ps = self.compose(["ps", "-q", service]);
        ps.stdin(Stdio::null());
        let o = sys::capture(ps)?;
        Ok((o.code == 0).then(|| o.out.trim().to_string()))
    }

    fn not_running(&self) -> Error {
        fail_hint("the broker is not running", self.broker_logs())
    }

    /// Polls from state `s` until the broker is in state `want`, for at most
    /// broker_key_timeout seconds; none means it died
    fn wait_broker(&self, mut s: State, want: State) -> Result<()> {
        let limit = self.rt.settings.key_timeout;
        let deadline = sys::now() + limit as i64;
        while s != want {
            if s == State::None {
                return Err(self.not_running());
            }
            if want == State::Waiting && s != State::Init {
                return Err(fail_hint(
                    format!("the broker is {} and does not wait for a key", s.text()),
                    self.broker_logs(),
                ));
            }
            if sys::now() >= deadline {
                sys::run(self.compose(["stop", "broker"]))?;
                return Err(fail_hint(
                    format!("the broker did not reach {} within {limit}s", want.text()),
                    self.broker_logs(),
                ));
            }
            sys::sleep(1)?;
            s = self.broker_state()?;
        }
        Ok(())
    }

    /// Decrypts the key on the host and pipes it into the broker (KEY-03); on a
    /// failure stops the broker and fails with `failure`, so no agent runs without
    /// it. INT and TERM end the transfer at once, also while age waits for a
    /// passphrase
    fn load_broker_key(&mut self, failure: &str) -> Result<()> {
        let mut age = Command::new("age");
        age.arg("-d");
        if let Some(i) = &self.rt.settings.identity {
            age.args(["-i", i]);
        }
        // stdin stays the terminal, where age asks for the passphrase
        age.arg(&self.rt.settings.key_file).stdout(Stdio::piped());
        let mut transfer = Transfer {
            children: Vec::new(),
        };
        let mut ok = false;
        if let Ok(mut child) = age.spawn() {
            let key = child.stdout.take();
            transfer.children.push(child);
            let mut load = self.compose(["exec", "-T", "broker", "broker-load-key"]);
            load.stdin(key.map_or_else(Stdio::null, Stdio::from));
            let loader = load.spawn();
            // drops the last handle of the pipe here, so age sees a dead loader
            drop(load);
            if let Ok(c) = loader {
                transfer.children.push(c);
                ok = true;
            }
        }
        loop {
            let (left, failed) = transfer.poll();
            if let Err(e) = sys::interrupted() {
                transfer.terminate();
                // the broker stops before the grace period of the processes; in a
                // process group of its own, a second Ctrl-C does not reach it
                let mut stop = self.compose(["stop", "broker"]);
                stop.stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .process_group(0);
                if !stop.status().is_ok_and(|s| s.success()) {
                    self.ui.warn(
                        "cannot stop the broker; it may still wait for a key",
                        format!("{}, then run '{} stop'", self.broker_logs(), prog()),
                    );
                }
                transfer.end();
                return Err(e);
            }
            if left == 0 {
                ok &= !failed;
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        if !ok {
            sys::run(self.compose(["stop", "broker"]))?;
            return Err(fail(failure));
        }
        Ok(())
    }

    fn load_key_and_serve(&mut self, failure: &str) -> Result<()> {
        self.load_broker_key(failure)?;
        self.wait_broker(self.broker_state()?, State::Serving)
    }

    /// Acts on a broker state other than none as CMD-31 says
    fn settle_broker(&mut self, s: State) -> Result<()> {
        let failure = "key load failed; the agent was not started";
        match s {
            State::None | State::Serving => return Ok(()),
            State::Minting => return self.wait_broker(s, State::Serving),
            State::Init => self.wait_broker(s, State::Waiting)?,
            State::Waiting => {}
            State::Stale => {
                sys::must(self.compose(["up", "-d", "--force-recreate", "--no-deps", "broker"]))?;
                self.wait_broker(self.broker_state()?, State::Waiting)?;
            }
        }
        self.load_key_and_serve(failure)
    }

    /// Warns when a new broker run has no time limit
    fn warn_no_runtime_limit(&mut self) {
        if self.rt.settings.max_runtime == "0" {
            self.ui.warn(
                "broker_max_runtime is 0: the broker runs without a time limit until it is stopped",
                "set broker_max_runtime in [broker] or --max-runtime to a duration, such as 4h",
            );
        }
    }

    /// Warns that explicit run options cannot change a reused broker
    fn warn_reused_broker(&mut self, run: &BrokerRun) {
        let mut opts = String::new();
        for (name, v) in [
            ("--max-runtime", &run.max_runtime),
            ("--revoke-grace", &run.revoke_grace),
        ] {
            if let Some(v) = v {
                opts += &format!(" {name}={v}");
            }
        }
        if !opts.is_empty() {
            self.ui.warn(
                "the running broker keeps its settings",
                format!("to apply{opts}, run '{} broker-restart{opts}'", prog()),
            );
        }
    }

    /// Starts the broker, loads the key when needed, and waits for serving (up)
    pub fn broker_up(&mut self, run: &BrokerRun, build: bool) -> Result<()> {
        self.proxy_up(build)?;
        // --no-deps keeps compose from waiting on the proxy health again
        let mut up = self.compose(["up", "-d"]);
        up.args(build.then_some("--build"))
            .args(["--no-deps", "broker"]);
        sys::must(up)?;
        let s = self.broker_state()?;
        match s {
            State::None => return Err(self.not_running()),
            State::Minting | State::Serving => self.warn_reused_broker(run),
            _ => self.warn_no_runtime_limit(),
        }
        self.settle_broker(s)
    }

    /// Starts the proxy, then the broker, loads the key when needed, and waits for
    /// serving (start)
    pub fn broker_start(&mut self, run: &BrokerRun) -> Result<()> {
        self.proxy_start()?;
        let mut s = self.broker_state()?;
        match s {
            State::None => {
                if run.max_runtime.is_some() || run.revoke_grace.is_some() {
                    sys::must(self.compose([
                        "up",
                        "-d",
                        "--force-recreate",
                        "--no-deps",
                        "broker",
                    ]))?;
                    self.warn_no_runtime_limit();
                } else {
                    sys::must(self.compose(["start", "broker"]))?;
                }
                s = self.broker_state()?;
                if s == State::None {
                    return Err(self.not_running());
                }
            }
            State::Stale => {}
            _ => self.warn_reused_broker(run),
        }
        self.settle_broker(s)
    }

    /// Recreates only the broker, loads the key, and waits for serving
    pub fn broker_restart(&mut self) -> Result<()> {
        sys::must(self.compose(["up", "-d", "--no-deps", "--force-recreate", "broker"]))?;
        self.warn_no_runtime_limit();
        self.wait_broker(self.broker_state()?, State::Waiting)?;
        self.load_key_and_serve("key load failed; the broker was stopped")
    }

    /// Reports the broker state and runs the gh check in the agent; changes nothing
    pub fn broker_check(&self) -> Result<()> {
        let s = self.broker_state()?;
        outln(&format!("broker: {}", s.text()));
        if self.container_id("agent")?.is_none_or(|id| id.is_empty()) {
            outln("agent not running");
            return Err(Error::Exit(1));
        }
        let repos = &self.rt.settings.repos;
        let code =
            sys::run(self.compose(["exec", "-T", "agent", "gh-token-client", "check", repos]))?;
        if s != State::Serving || code != 0 {
            return Err(Error::Exit(1));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn permissions_become_json_in_their_order() {
        assert_eq!(
            parse_perms("contents:write,actions:read").unwrap(),
            r#"{"contents":"write","actions":"read"}"#
        );
        for bad in [
            "",
            "a:read,",
            "a:read,,b:read",
            "a:x",
            "A:read",
            "a:read,a:write",
        ] {
            assert!(parse_perms(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn numbers_and_durations() {
        assert_eq!(in_range("010", 10, 600), Some(10));
        assert_eq!(in_range("99999999999999999999999", 10, 600), None);
        assert_eq!(in_range("+10", 10, 600), None);
        for ok in ["0", "4h", "90", "010m"] {
            assert!(valid_runtime(ok), "{ok}");
        }
        for bad in ["", "0h", "00", "4w", "h"] {
            assert!(!valid_runtime(bad), "{bad}");
        }
    }

    #[test]
    fn the_probe_answer_gives_the_state() {
        for (out, want) in [
            ("init 0 1", State::Init),
            ("serving 1 0", State::Serving),
            ("serving 1 1", State::Stale),
            ("serving 0 0", State::Minting),
        ] {
            assert_eq!(State::read(out), Ok(want), "{out}");
        }
        assert_eq!(State::read("odd 1 1"), Err("odd".into()));
    }
}
