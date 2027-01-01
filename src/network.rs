//! The networks (AD-100): `<name>.proxy`, the way out of a proxy, and
//! `<name>.agent`, which has no way out and connects the agent of a project with
//! its proxy

use std::collections::BTreeMap;
use std::net::Ipv4Addr;

use serde::Deserialize;

use crate::app::{App, prog};
use crate::container::{AGENT, Owner, PROJECT, PROXY, networks_of, podman_out};
use crate::error::{Result, fail, fail_hint};
use crate::isolation::isolation_of;

pub const PROXY_PORT: u16 = 3128;

/// The hardware address of the proxy in the network of an agent. With another one, an
/// agent that runs can send to that of the old proxy for 20 s and longer: it keeps what
/// it knows, and can miss the message of the new proxy
pub fn mac(ip: Ipv4Addr) -> String {
    let [a, b, c, d] = ip.octets();
    format!("02:42:{a:02x}:{b:02x}:{c:02x}:{d:02x}")
}

/// The fixed addresses in the network of the agent. Without them, Podman gives a
/// restarted container the next free one
#[derive(Debug, PartialEq, Eq)]
pub struct Addresses {
    pub proxy: Ipv4Addr,
    pub agent: Ipv4Addr,
}

/// What podman network inspect says about a network
#[derive(Deserialize)]
struct Inspect {
    driver: String,
    internal: bool,
    dns_enabled: bool,
    #[serde(default)]
    ipv6_enabled: bool,
    #[serde(default)]
    subnets: Vec<Subnet>,
    #[serde(default)]
    options: BTreeMap<String, String>,
    #[serde(default)]
    labels: BTreeMap<String, String>,
}

#[derive(Deserialize)]
struct Subnet {
    subnet: String,
}

/// The options of podman network create. `strict`: else each container of the
/// host reaches the proxy over its way out, and could use what it allows
fn options(role: &str) -> &'static [&'static str] {
    match role {
        PROXY => &["--opt=isolate=strict"],
        _ => &["--internal", "--disable-dns"],
    }
}

/// The second and third address of a subnet such as 10.89.1.0/24
fn addresses(subnet: &str) -> Option<Addresses> {
    let (base, prefix) = subnet.split_once('/')?;
    let base: Ipv4Addr = base.parse().ok()?;
    if prefix.parse::<u8>().ok()? > 29 {
        return None;
    }
    let at = |n: u32| Some(Ipv4Addr::from(u32::from(base).checked_add(n)?));
    Some(Addresses {
        proxy: at(2)?,
        agent: at(3)?,
    })
}

/// IV-07: what differs from the settings of the network for `role`, and the
/// addresses in it. An existing network can be of any kind
fn check(role: &str, project: &str, text: &str) -> std::result::Result<Addresses, String> {
    let all: Vec<Inspect> = serde_json::from_str(text)
        .map_err(|e| format!("podman network inspect cannot be read: {e}"))?;
    let [n] = all.as_slice() else {
        return Err("podman network inspect does not show one network".into());
    };
    let mut out = Vec::new();
    if n.labels.get(PROJECT).is_none_or(|p| p != project) {
        out.push("it was not made for this project");
    }
    if n.driver != "bridge" {
        out.push("it is not a bridge");
    }
    if role == AGENT {
        if !n.internal {
            out.push("it has a way out");
        }
        if n.dns_enabled {
            out.push("it resolves names");
        }
    } else {
        if n.internal {
            out.push("it has no way out");
        }
        if n.options.get("isolate").is_none_or(|o| o != "strict") {
            out.push("other containers of the host reach it");
        }
    }
    let found = match n.subnets.as_slice() {
        [s] if !n.ipv6_enabled => addresses(&s.subnet),
        _ => None,
    };
    if found.is_none() {
        out.push("it has not one IPv4 subnet with room for two containers");
    }
    match found {
        Some(a) if out.is_empty() => Ok(a),
        _ => Err(out.join(", ")),
    }
}

impl App {
    /// Makes a network where it is missing, checks it, and returns the addresses in
    /// it. Podman chooses a free subnet
    pub fn network(&self, owner: &Owner, role: &str) -> Result<Addresses> {
        let name = owner.container(role);
        let label = format!("--label={PROJECT}={}", owner.name);
        let mut args = vec!["network", "create", "--ignore", &label];
        args.extend(options(role));
        args.push(&name);
        podman_out(args, &format!("cannot create the network {name}"))?;
        self.checked_network(&owner.name, role)
    }

    /// The addresses in a network that must exist
    pub fn checked_network(&self, project: &str, role: &str) -> Result<Addresses> {
        let name = format!("{project}.{role}");
        let text = podman_out(
            ["network", "inspect", &name],
            &format!("cannot read the settings of the network {name}"),
        )?;
        check(role, project, &text).map_err(|why| {
            let run = prog();
            fail_hint(
                format!("the network {name} is not one of the sandbox: {why}"),
                format!("run '{run} down' and '{run} up'; if it stays, see 'podman network rm'"),
            )
        })
    }

    /// Connects the running container `proxy` to a network of an agent, at the
    /// address that this agent knows. One that is connected stays, so the others
    /// keep their connections
    pub fn join(&self, proxy: &str, network: &str, at: Ipv4Addr) -> Result<()> {
        let address = || networks_of(proxy).map(|mut n| n.remove(network));
        let old = address()?;
        if old.as_deref() == Some(&at.to_string()) {
            return Ok(());
        }
        if !isolation_of(proxy)?.joins_while_running() {
            return Err(fail_hint(
                format!("{proxy} runs in gVisor, and is not connected to the network {network}"),
                format!("run '{} up'", prog()),
            ));
        }
        if old.is_some() {
            self.leave(proxy, network)?;
        }
        let what = format!("cannot connect {proxy} to the network {network}");
        let ip = format!("--ip={at}");
        let mac = format!("--mac-address={}", mac(at));
        podman_out(["network", "connect", &ip, &mac, network, proxy], &what)?;
        match address()? {
            Some(a) if a == at.to_string() => Ok(()),
            _ => Err(fail(format!("{what} at {at}"))),
        }
    }

    pub fn leave(&self, proxy: &str, network: &str) -> Result<()> {
        podman_out(
            ["network", "disconnect", network, proxy],
            &format!("cannot disconnect {proxy} from the network {network}"),
        )
        .map(|_| ())
    }

    /// Removes the networks of an owner; one that only has their name stays
    pub fn remove_networks(&mut self, owner: &Owner) -> Result<()> {
        self.remove_these_networks(owner, &[AGENT, PROXY])
    }

    pub fn remove_these_networks(&mut self, owner: &Owner, roles: &[&str]) -> Result<()> {
        let filter = format!("--filter=label={PROJECT}={}", owner.name);
        let all = podman_out(
            ["network", "ls", "--format={{.Name}}", &filter],
            &format!("cannot list the networks of '{}'", owner.name),
        )?;
        for role in roles {
            let name = owner.container(role);
            if all.lines().any(|l| l == name) {
                podman_out(
                    ["network", "rm", &name],
                    &format!("cannot remove the network {name}"),
                )?;
                self.ui.ok(&name, "Removed", "network");
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const INNER: &str = r#"[{"name":"d.agent","driver":"bridge","subnets":[{"subnet":"10.89.1.0/24"}],
        "ipv6_enabled":false,"internal":true,"dns_enabled":false,"labels":{"sbxctr.project":"d"}}]"#;
    const OUTER: &str = r#"[{"name":"d.proxy","driver":"bridge","subnets":[{"subnet":"10.89.0.0/24","gateway":"10.89.0.1"}],
        "ipv6_enabled":false,"internal":false,"dns_enabled":true,"options":{"isolate":"strict"},"labels":{"sbxctr.project":"d"}}]"#;

    #[test]
    fn both_containers_get_fixed_addresses() {
        let a = addresses("10.89.1.0/24").unwrap();
        assert_eq!(a.proxy.to_string(), "10.89.1.2");
        assert_eq!(mac(a.proxy), "02:42:0a:59:01:02");
        assert_eq!(a.agent.to_string(), "10.89.1.3");
        for bad in ["", "10.89.1.0", "10.89.1.0/30", "fd00::/64", "x/24"] {
            assert_eq!(addresses(bad), None, "{bad}");
        }
    }

    #[test]
    fn a_network_of_another_kind_is_found() {
        assert!(check(AGENT, "d", INNER).is_ok());
        assert!(check(PROXY, "d", OUTER).is_ok());
        for (role, from, to, want) in [
            (
                AGENT,
                r#""d"}"#,
                r#""e"}"#,
                "it was not made for this project",
            ),
            (AGENT, "bridge", "macvlan", "it is not a bridge"),
            (
                AGENT,
                r#""internal":true"#,
                r#""internal":false"#,
                "it has a way out",
            ),
            (
                AGENT,
                r#""dns_enabled":false"#,
                r#""dns_enabled":true"#,
                "it resolves names",
            ),
            (
                AGENT,
                r#"ipv6_enabled":false"#,
                r#"ipv6_enabled":true"#,
                "it has not one IPv4 subnet with room for two containers",
            ),
            (
                PROXY,
                r#""internal":false"#,
                r#""internal":true"#,
                "it has no way out",
            ),
            (
                PROXY,
                "strict",
                "true",
                "other containers of the host reach it",
            ),
        ] {
            let text = if role == AGENT { INNER } else { OUTER };
            assert!(text.contains(from), "{from}");
            assert_eq!(check(role, "d", &text.replace(from, to)), Err(want.into()));
        }
        for bad in ["", "[]", "[{}]"] {
            assert!(check(AGENT, "d", bad).is_err(), "{bad}");
        }
    }
}
