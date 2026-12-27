//! The checks C1 to C11 against running containers.

use std::fs;
use std::os::unix::fs::MetadataExt;
use std::time::Instant;

use bollard::Docker;
use bollard::models::ContainerInspectResponse;
use bollard::query_parameters::InspectContainerOptions;
use ring::digest::{SHA256, digest};
use ring::rand::{SecureRandom, SystemRandom};
use serde_json::json;
use tokio::io::AsyncWriteExt;
use tokio::net::TcpListener;

use crate::exec::{self, Output};
use crate::spec::{self, Runtime};
use crate::{At, Res};

const PROXIED: &str = "443,proxyport=3128";

struct Checker<'a> {
    docker: &'a Docker,
    agent: String,
    upstream: String,
    /// Inspect output of agent and proxy
    inspected: [ContainerInspectResponse; 2],
}

pub async fn run(docker: &Docker, name: &str) -> Res<i32> {
    let (agent, proxy) = (spec::agent(name), spec::proxy(name));
    let checker = Checker {
        docker,
        inspected: [
            inspect(docker, &agent).await?,
            inspect(docker, &proxy).await?,
        ],
        agent,
        upstream: spec::upstream(name),
    };
    let c = &checker;
    let mut report = Report::default();
    report.add("C1", "runtime", c.runtime().await);
    report.add("C2", "allowed host", c.allowed_host().await);
    report.add("C3", "denied host", c.denied_host().await);
    report.add("C4", "direct egress", c.direct_egress().await);
    report.add("C5", "host access", c.host_access().await);
    report.add("C6", "exec result", c.exec_result().await);
    report.add("C7", "exec stdin", c.exec_stdin().await);
    report.add("C8", "exec TTY", c.exec_tty().await);
    report.add("C9", "hardening", c.hardening().await);
    report.add("C10", "bind mount", c.bind_mount().await);
    report.add("C11", "exec time", c.exec_time().await);
    println!(
        "{}",
        json!({"step": "check", "passed": report.passed, "failed": report.failed})
    );
    Ok((report.failed > 0).into())
}

async fn inspect(docker: &Docker, container: &str) -> Res<ContainerInspectResponse> {
    docker
        .inspect_container(container, None::<InspectContainerOptions>)
        .await
        .at("inspect container", container)
}

#[derive(Default)]
struct Report {
    passed: u32,
    failed: u32,
}

impl Report {
    /// Ok and Err both hold what was observed.
    fn add(&mut self, id: &str, name: &str, result: Res<String>) {
        let pass = result.is_ok();
        let (Ok(detail) | Err(detail)) = result;
        println!(
            "{}",
            json!({"id": id, "name": name, "pass": pass, "detail": detail})
        );
        if pass {
            self.passed += 1;
        } else {
            self.failed += 1;
        }
    }
}

fn verdict(pass: bool, detail: String) -> Res<String> {
    if pass { Ok(detail) } else { Err(detail) }
}

impl Checker<'_> {
    async fn agent(&self, cmd: &[&str]) -> Res<Output> {
        exec::capture(self.docker, &self.agent, cmd, None, None).await
    }

    fn label(&self, key: &str) -> &str {
        let config = self.inspected[0].config.as_ref();
        let labels = config.and_then(|c| c.labels.as_ref());
        labels.and_then(|l| l.get(key)).map_or("", String::as_str)
    }

    async fn runtime(&self) -> Res<String> {
        let runtimes = self.inspected.each_ref().map(|container| {
            let labels = container.config.as_ref().and_then(|c| c.labels.as_ref());
            let host = container.host_config.as_ref();
            (
                labels.and_then(|l| l.get(spec::LABEL_RUNTIME)),
                host.and_then(|h| h.runtime.as_ref()),
            )
        });
        let as_requested = runtimes
            .iter()
            .all(|(want, got)| want.is_some() && want == got);
        let host = fs::read_to_string("/proc/sys/kernel/osrelease").at("read", "osrelease")?;
        let guest = self.agent(&["uname", "-r"]).await?.stdout;
        let (host, guest) = (host.trim(), guest.trim());
        let shared = self.label(spec::LABEL_RUNTIME) == Runtime::Runc.as_str();
        verdict(
            as_requested && !guest.is_empty() && (host == guest) == shared,
            format!(
                "transport={} agent={:?} proxy={:?} kernel={guest} host={host}",
                self.label(spec::LABEL_TRANSPORT),
                runtimes[0].1,
                runtimes[1].1
            ),
        )
    }

    async fn through_proxy(&self, host: &str) -> Res<Output> {
        let address = format!("PROXY:127.0.0.1:{host}:{PROXIED}");
        self.agent(&["socat", "-", &address]).await
    }

    async fn allowed_host(&self) -> Res<String> {
        let out = self.through_proxy("allowed.test").await?;
        verdict(out.stdout.trim() == "upstream-ok", format!("{out:?}"))
    }

    async fn denied_host(&self) -> Res<String> {
        let out = self.through_proxy("denied.test").await?;
        verdict(denied(&out), format!("{out:?}"))
    }

    async fn direct_egress(&self) -> Res<String> {
        let out = self.connect(&self.agent, spec::UPSTREAM_IP, 443).await?;
        verdict(blocked(&out), format!("{out:?}"))
    }

    async fn connect(&self, container: &str, ip: &str, port: u16) -> Res<Output> {
        let address = format!("TCP:{ip}:{port},connect-timeout=5");
        let cmd = ["socat", "-", &address];
        exec::capture(self.docker, container, &cmd, None, None).await
    }

    async fn host_access(&self) -> Res<String> {
        let listener = TcpListener::bind("0.0.0.0:0")
            .await
            .at("listen on", "host")?;
        let port = listener.local_addr().at("listen on", "host")?.port();
        let server = tokio::spawn(async move {
            while let Ok((mut client, _)) = listener.accept().await {
                let _ = client.write_all(b"host-ok\n").await;
            }
        });
        let control = self
            .connect(&self.upstream, spec::EXT_GATEWAY, port)
            .await?;
        let mut pass = control.stdout.trim() == "host-ok";
        let mut detail = format!("control: {control:?}");
        for ip in [spec::EXT_GATEWAY, spec::INT_GATEWAY] {
            let out = self.connect(&self.agent, ip, port).await?;
            pass &= blocked(&out);
            detail += &format!("; agent to {ip}: {out:?}");
        }
        server.abort();
        verdict(pass, detail)
    }

    async fn exec_result(&self) -> Res<String> {
        let out = self
            .agent(&["sh", "-c", "echo o; echo e >&2; exit 7"])
            .await?;
        let got = (out.stdout.as_str(), out.stderr.as_str(), out.code);
        verdict(got == ("o\n", "e\n", 7), format!("{out:?}"))
    }

    async fn exec_stdin(&self) -> Res<String> {
        let mut bytes = vec![0; 1 << 20];
        SystemRandom::new()
            .fill(&mut bytes)
            .map_err(|_| "read random bytes: failed")?;
        let want: String = digest(&SHA256, &bytes)
            .as_ref()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        let cmd = ["sha256sum"];
        let out = exec::capture(self.docker, &self.agent, &cmd, Some(&bytes), None).await?;
        let got = out.stdout.split_whitespace().next();
        verdict(
            got == Some(&want) && out.code == 0,
            format!("want {want}, got {out:?}"),
        )
    }

    async fn exec_tty(&self) -> Res<String> {
        // The size can arrive after the start of the command
        let script = "for i in $(seq 50); do s=$(stty size); \
            [ \"$s\" = '40 120' ] && break; sleep 0.1; done; echo \"$s after $i\"";
        let cmd = ["bash", "-c", script];
        let out = exec::capture(self.docker, &self.agent, &cmd, None, Some((40, 120))).await?;
        verdict(out.stdout.starts_with("40 120 "), format!("{out:?}"))
    }

    async fn hardening(&self) -> Res<String> {
        let own = self.agent(&["cat", "/proc/self/status"]).await?;
        // -s: processes can end between listing and reading
        let script = "cat $(grep -ls '^PPid:[[:space:]]*1$' /proc/[0-9]*/status)";
        let child = self.agent(&["sh", "-c", script]).await?;
        let (own, child) = (privileges(&own.stdout), privileges(&child.stdout));
        verdict(
            [&own, &child]
                .into_iter()
                .all(|list| !list.is_empty() && list.iter().all(|p| p.ends_with(HARDENED))),
            format!("exec: {own:?}; children of PID 1: {child:?}"),
        )
    }

    async fn bind_mount(&self) -> Res<String> {
        let mounts = self.inspected[0].mounts.iter().flatten();
        let source = mounts
            .filter(|m| m.destination.as_deref() == Some("/workspaces"))
            .find_map(|m| m.source.as_ref())
            .ok_or("inspect: no mount at /workspaces")?;
        let path = format!("{source}/check-c10");
        // A file of an earlier run must not make this one pass
        let text = format!("c10-{}", std::process::id());
        let script = "printf %s \"$1\" >/workspaces/check-c10";
        let out = self.agent(&["sh", "-c", script, "c10", &text]).await?;
        if out.code != 0 {
            return Err(format!("{out:?}"));
        }
        let content = fs::read_to_string(&path).at("read", &path)?;
        let owner = fs::metadata(&path).at("inspect", &path)?.uid();
        fs::remove_file(&path).at("remove", &path)?;
        verdict(
            content == text && owner == 1000,
            format!("{path}: content '{content}', owner {owner}"),
        )
    }

    async fn exec_time(&self) -> Res<String> {
        let mut times = Vec::new();
        for _ in 0..10 {
            let start = Instant::now();
            let out = self.agent(&["true"]).await?;
            times.push(start.elapsed().as_secs_f64() * 1000.0);
            if out.code != 0 {
                return Err(format!("{out:?}"));
            }
        }
        Ok(format!("median {:.1} ms", median(times)))
    }
}

/// socat prints the reason of the 403 answer, not the number.
fn denied(out: &Output) -> bool {
    !out.stdout.contains("upstream-ok") && out.stderr.contains("CONNECT denied.test:443: Forbidden")
}

/// The connection itself failed. Any other error, such as a missing socat,
/// says nothing about the network.
fn blocked(out: &Output) -> bool {
    let reasons = [
        "Network is unreachable",
        "No route to host",
        "Connection refused",
        "Connection timed out",
    ];
    out.code != 0 && out.stdout.is_empty() && reasons.iter().any(|r| out.stderr.contains(r))
}

const HARDENED: &str = " uid=1000 capeff=0 nnp=1";

/// One line per process of joined /proc/<pid>/status files.
fn privileges(status: &str) -> Vec<String> {
    let mut list: Vec<String> = Vec::new();
    for line in status.lines() {
        let (key, value) = line.split_once(':').unwrap_or_default();
        let value = value.trim();
        let field = match key {
            "Name" => {
                list.push(value.into());
                continue;
            }
            // Real, effective, saved, and file system UID
            "Uid" => {
                let mut ids: Vec<&str> = value.split_whitespace().collect();
                ids.dedup();
                format!(" uid={}", ids.join("/"))
            }
            "CapEff" => match value.trim_start_matches('0') {
                "" => " capeff=0".into(),
                caps => format!(" capeff={caps}"),
            },
            "NoNewPrivs" => format!(" nnp={value}"),
            _ => continue,
        };
        if let Some(last) = list.last_mut() {
            *last += &field;
        }
    }
    list
}

/// Mean of the two middle values for an even count.
fn median(mut values: Vec<f64>) -> f64 {
    values.sort_by(f64::total_cmp);
    let mid = values.len() / 2;
    if values.len().is_multiple_of(2) {
        (values[mid - 1] + values[mid]) / 2.0
    } else {
        values[mid]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn failed(stderr: &str) -> Output {
        Output {
            stderr: stderr.into(),
            code: 1,
            ..Default::default()
        }
    }

    #[test]
    fn only_a_403_is_denied() {
        assert!(denied(&failed("W CONNECT denied.test:443: Forbidden")));
        assert!(!denied(&failed(
            "W CONNECT denied.test:443: Service Unavailable"
        )));
        assert!(!denied(&failed("Connection refused")));
    }

    #[test]
    fn only_a_connect_error_is_blocked() {
        assert!(blocked(&failed("E TCP:1.2.3.4:5: Network is unreachable")));
        assert!(!blocked(&failed("exec: \"socat\": not found")));
        let connected = Output {
            code: 0,
            ..failed("Connection refused")
        };
        assert!(!blocked(&connected));
    }

    #[test]
    fn reads_privileges_of_each_process() {
        let status = "Name:\ta\nUid:\t1000\t1000\t1000\t1000\nCapEff:\t0000000000000000\n\
            NoNewPrivs:\t1\nName:\tb\nUid:\t1000\t0\t0\t0\nCapEff:\t00000000a80425fb\n\
            NoNewPrivs:\t0\n";
        let list = privileges(status);
        assert_eq!(list[0], format!("a{HARDENED}"));
        assert_eq!(list[1], "b uid=1000/0 capeff=a80425fb nnp=0");
    }

    #[test]
    fn median_of_even_and_odd() {
        assert_eq!(median(vec![3.0, 1.0, 2.0]), 2.0);
        assert_eq!(median(vec![4.0, 1.0, 2.0, 3.0]), 2.5);
    }
}
