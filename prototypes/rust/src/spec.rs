//! Pure description of the objects: names, networks, containers, squid config.

use std::collections::HashMap;
use std::path::PathBuf;

use bollard::models::{
    ContainerCreateBody, EndpointIpamConfig, EndpointSettings, HealthConfig, HostConfig, Ipam,
    IpamConfig, Mount, MountType, NetworkCreateRequest, NetworkingConfig, RestartPolicy,
    RestartPolicyNameEnum,
};
use clap::ValueEnum;

pub const LABEL: &str = "sbxproto";
pub const LABEL_RUNTIME: &str = "sbxproto.runtime";
pub const LABEL_TRANSPORT: &str = "sbxproto.transport";

pub const UPSTREAM_IP: &str = "172.30.10.20";
pub const EXT_GATEWAY: &str = "172.30.10.1";
pub const INT_GATEWAY: &str = "172.30.11.1";
pub const PROXY_INT_IP: &str = "172.30.11.10";
const PROXY_EXT_IP: &str = "172.30.10.10";
const AGENT_IP: &str = "172.30.11.20";

const SOCKET_DIR: &str = "/run/egress";
const SOCKET: &str = "/run/egress/http.sock";
const SECOND: i64 = 1_000_000_000;

#[derive(Clone, Copy, Debug, PartialEq, ValueEnum)]
pub enum Runtime {
    Runc,
    #[value(name = "io.containerd.kata.v2")]
    Kata,
}

impl Runtime {
    pub fn as_str(self) -> &'static str {
        match self {
            Runtime::Runc => "runc",
            Runtime::Kata => "io.containerd.kata.v2",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, ValueEnum)]
pub enum Transport {
    Socket,
    Net,
}

impl Transport {
    pub fn as_str(self) -> &'static str {
        match self {
            Transport::Socket => "socket",
            Transport::Net => "net",
        }
    }
}

pub struct Plan {
    pub name: String,
    pub runtime: Runtime,
    pub proxy_runtime: Runtime,
    pub transport: Transport,
    pub image: String,
    pub work_dir: PathBuf,
}

/// Docker's own rule for names; it also keeps `work-<name>` in one directory.
pub fn valid_name(name: &str) -> bool {
    name.starts_with(|c: char| c.is_ascii_alphanumeric())
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "_.-".contains(c))
}

pub fn agent(name: &str) -> String {
    format!("{name}.agent")
}

pub fn proxy(name: &str) -> String {
    format!("{name}.proxy")
}

pub fn upstream(name: &str) -> String {
    format!("{name}.upstream")
}

/// Splits an image into the name and tag parameters of a pull. The engine
/// pulls all tags when none is given, so add the usual default.
pub fn image_and_tag(image: &str) -> (&str, &str) {
    match image.rsplit_once(':') {
        _ if image.contains('@') => (image, ""),
        Some((name, tag)) if !tag.contains('/') => (name, tag),
        _ => (image, "latest"),
    }
}

/// Settings of an endpoint with a static address.
pub fn endpoint(ip: &str) -> EndpointSettings {
    EndpointSettings {
        ipam_config: Some(EndpointIpamConfig {
            ipv4_address: Some(ip.into()),
            ..Default::default()
        }),
        ..Default::default()
    }
}

/// Squid allows CONNECT to allowed.test:443 and nothing else.
fn squid_config(transport: Transport) -> String {
    let listen = match transport {
        Transport::Socket => "127.0.0.1",
        Transport::Net => "0.0.0.0",
    };
    // dstdomain -n: no reverse lookup for a CONNECT to an address
    // max_filedescriptors: squid allocates tables for the whole ulimit
    format!(
        "http_port {listen}:3128
hosts_file /etc/hosts
acl target dstdomain -n allowed.test
acl tls port 443
http_access allow CONNECT target tls
http_access deny all
cache deny all
access_log none
cache_log /dev/null
pid_filename none
max_filedescriptors 1024
"
    )
}

fn strings(items: &[&str]) -> Vec<String> {
    items.iter().map(|s| s.to_string()).collect()
}

impl Plan {
    pub fn volume(&self) -> String {
        format!("{}_egress", self.name)
    }

    pub fn ext(&self) -> String {
        format!("{}_ext", self.name)
    }

    pub fn int(&self) -> String {
        format!("{}_int", self.name)
    }

    pub fn socket(&self) -> String {
        format!("{}.socket", self.name)
    }

    pub fn labels(&self) -> HashMap<String, String> {
        HashMap::from([(LABEL.into(), self.name.clone())])
    }

    pub fn networks(&self) -> Vec<NetworkCreateRequest> {
        let network = |name, subnet: &str| NetworkCreateRequest {
            name,
            driver: Some("bridge".into()),
            ipam: Some(Ipam {
                config: Some(vec![IpamConfig {
                    subnet: Some(subnet.into()),
                    ..Default::default()
                }]),
                ..Default::default()
            }),
            labels: Some(self.labels()),
            ..Default::default()
        };
        let mut networks = vec![network(self.ext(), "172.30.10.0/24")];
        if self.transport == Transport::Net {
            // isolated: the host gets no address on the bridge
            let mode = "com.docker.network.bridge.gateway_mode_ipv4";
            networks.push(NetworkCreateRequest {
                internal: Some(true),
                options: Some(HashMap::from([(mode.into(), "isolated".into())])),
                ..network(self.int(), "172.30.11.0/24")
            });
        }
        networks
    }

    fn container(
        &self,
        user: &str,
        runtime: Runtime,
        cmd: Vec<String>,
        host: HostConfig,
    ) -> ContainerCreateBody {
        let mut labels = self.labels();
        labels.insert(LABEL_RUNTIME.into(), runtime.as_str().into());
        labels.insert(LABEL_TRANSPORT.into(), self.transport.as_str().into());
        ContainerCreateBody {
            image: Some(self.image.clone()),
            user: Some(user.into()),
            cmd: Some(cmd),
            labels: Some(labels),
            host_config: Some(HostConfig {
                runtime: Some(runtime.as_str().into()),
                ..host
            }),
            ..Default::default()
        }
    }

    fn egress(&self, read_only: bool) -> Mount {
        Mount {
            typ: Some(MountType::VOLUME),
            source: Some(self.volume()),
            target: Some(SOCKET_DIR.into()),
            read_only: Some(read_only),
            ..Default::default()
        }
    }

    /// Gives the socket directory to the user of the proxy.
    pub fn socket_body(&self) -> ContainerCreateBody {
        let host = HostConfig {
            network_mode: Some("none".into()),
            mounts: Some(vec![self.egress(false)]),
            ..Default::default()
        };
        let cmd = strings(&["chown", "13:13", SOCKET_DIR]);
        self.container("0", Runtime::Runc, cmd, host)
    }

    pub fn upstream_body(&self) -> ContainerCreateBody {
        let host = HostConfig {
            network_mode: Some(self.ext()),
            ..Default::default()
        };
        let cmd = strings(&[
            "socat",
            "TCP-LISTEN:443,fork,reuseaddr",
            "SYSTEM:echo upstream-ok",
        ]);
        ContainerCreateBody {
            networking_config: networking(self.ext(), UPSTREAM_IP),
            ..self.container("0", Runtime::Runc, cmd, host)
        }
    }

    pub fn proxy_body(&self) -> ContainerCreateBody {
        // `wait -n`: the container ends when squid or socat ends
        let mut script = String::from("printf %s \"$1\" >/tmp/squid.conf\n");
        let mut health = String::from("exec 3<>/dev/tcp/127.0.0.1/3128");
        if self.transport == Transport::Socket {
            script += &format!(
                "socat UNIX-LISTEN:{SOCKET},fork,mode=666,unlink-early TCP:127.0.0.1:3128 &\n"
            );
            health += &format!(" && test -S {SOCKET}");
        }
        script += "squid -N -f /tmp/squid.conf &\nwait -n; exit 1";
        let config = squid_config(self.transport);

        let host = HostConfig {
            network_mode: Some(self.ext()),
            mounts: Some(vec![self.egress(false)]),
            readonly_rootfs: Some(true),
            tmpfs: Some(HashMap::from([("/tmp".into(), String::new())])),
            extra_hosts: Some(vec![
                format!("allowed.test:{UPSTREAM_IP}"),
                format!("denied.test:{UPSTREAM_IP}"),
            ]),
            ..hardened()
        };
        let cmd = strings(&["bash", "-c", &script, "proxy", &config]);
        ContainerCreateBody {
            healthcheck: Some(HealthConfig {
                test: Some(strings(&["CMD", "bash", "-c", &health])),
                interval: Some(SECOND),
                timeout: Some(5 * SECOND),
                retries: Some(90),
                ..Default::default()
            }),
            networking_config: networking(self.ext(), PROXY_EXT_IP),
            ..self.container("13:13", self.proxy_runtime, cmd, host)
        }
    }

    pub fn agent_body(&self) -> ContainerCreateBody {
        let net = self.transport == Transport::Net;
        let target = if net {
            format!("TCP:{PROXY_INT_IP}:3128")
        } else {
            format!("UNIX-CONNECT:{SOCKET}")
        };
        let listen = "TCP-LISTEN:3128,bind=127.0.0.1,fork,reuseaddr";
        let work = Mount {
            typ: Some(MountType::BIND),
            source: Some(self.work_dir.display().to_string()),
            target: Some("/workspaces".into()),
            ..Default::default()
        };
        let host = HostConfig {
            network_mode: Some(if net { self.int() } else { "none".into() }),
            mounts: Some(vec![self.egress(true), work]),
            ..hardened()
        };
        let cmd = strings(&["socat", listen, &target]);
        ContainerCreateBody {
            networking_config: net.then(|| networking(self.int(), AGENT_IP)).flatten(),
            ..self.container("1000:1000", self.runtime, cmd, host)
        }
    }
}

fn networking(network: String, ip: &str) -> Option<NetworkingConfig> {
    Some(NetworkingConfig {
        endpoints_config: Some(HashMap::from([(network, endpoint(ip))])),
    })
}

/// Settings that proxy and agent share.
fn hardened() -> HostConfig {
    HostConfig {
        cap_drop: Some(strings(&["ALL"])),
        security_opt: Some(strings(&["no-new-privileges:true"])),
        init: Some(true),
        restart_policy: Some(RestartPolicy {
            name: Some(RestartPolicyNameEnum::NO),
            ..Default::default()
        }),
        ..Default::default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plan(transport: Transport) -> Plan {
        Plan {
            name: "t".into(),
            runtime: Runtime::Kata,
            proxy_runtime: Runtime::Runc,
            transport,
            image: "i:1".into(),
            work_dir: "/w/work-t".into(),
        }
    }

    fn host(body: &ContainerCreateBody) -> &HostConfig {
        body.host_config.as_ref().unwrap()
    }

    #[test]
    fn names() {
        assert!(valid_name("a1_b.c-d"));
        for bad in ["", ".a", "a/b", "../a", "a b"] {
            assert!(!valid_name(bad), "{bad}");
        }
    }

    #[test]
    fn image_references() {
        assert_eq!(image_and_tag("ghcr.io/a/b:1"), ("ghcr.io/a/b", "1"));
        assert_eq!(image_and_tag("host:5000/a"), ("host:5000/a", "latest"));
        assert_eq!(image_and_tag("a@sha256:12"), ("a@sha256:12", ""));
    }

    #[test]
    fn squid_denies_last() {
        for (transport, port) in [
            (Transport::Socket, "http_port 127.0.0.1:3128"),
            (Transport::Net, "http_port 0.0.0.0:3128"),
        ] {
            let config = squid_config(transport);
            assert!(config.starts_with(port));
            let last = config.lines().rfind(|l| l.starts_with("http_access"));
            assert_eq!(last, Some("http_access deny all"));
        }
    }

    #[test]
    fn socket_agent_has_no_network() {
        let p = plan(Transport::Socket);
        let agent = p.agent_body();
        assert_eq!(p.networks().len(), 1);
        assert_eq!(host(&agent).network_mode.as_deref(), Some("none"));
        assert_eq!(agent.networking_config, None);
        assert_eq!(
            host(&agent).mounts.as_ref().unwrap()[0].read_only,
            Some(true)
        );
    }

    #[test]
    fn net_agent_is_only_on_the_internal_network() {
        let p = plan(Transport::Net);
        let agent = p.agent_body();
        let networks = p.networks();
        assert_eq!(networks[1].internal, Some(true));
        assert_eq!(host(&agent).network_mode.as_deref(), Some("t_int"));
        let endpoints = agent.networking_config.unwrap().endpoints_config.unwrap();
        assert_eq!(
            endpoints,
            HashMap::from([("t_int".into(), endpoint(AGENT_IP))])
        );
        assert!(!p.proxy_body().cmd.unwrap()[2].contains("socat"));
    }

    #[test]
    fn hardening_and_runtimes() {
        let p = plan(Transport::Socket);
        for (body, runtime) in [
            (p.agent_body(), "io.containerd.kata.v2"),
            (p.proxy_body(), "runc"),
        ] {
            let host = host(&body);
            assert_eq!(host.runtime.as_deref(), Some(runtime));
            assert_eq!(host.cap_drop, Some(vec!["ALL".into()]));
            assert_eq!(
                host.security_opt,
                Some(vec!["no-new-privileges:true".into()])
            );
            assert_eq!(host.init, Some(true));
            assert_eq!(body.labels.unwrap()[LABEL], "t");
        }
        assert_eq!(host(&p.upstream_body()).runtime.as_deref(), Some("runc"));
    }
}
