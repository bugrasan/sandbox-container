//! The hosts that the agent may reach (AD-99): the checks of a list, and the file
//! that Squid reads

use crate::sys::{quoted, re};
use crate::ui::Message;

/// Hosts that common tools need, for the files of config gen
const EXAMPLE: &str = include_str!("example-hosts");

/// The host of `entry` in small letters, with its leading dot, or what is wrong
/// with it. Squid takes a wrong entry without a word, and it never matches
pub fn host(entry: &str) -> Result<String, Message> {
    let bad = |why: &str, hint: String| Err((format!("host {} {why}", quoted(entry)), hint));
    let form = || "write a name such as github.com, or .github.com with all its subdomains";
    let h = entry.to_ascii_lowercase();
    let name = h.strip_prefix('.').unwrap_or(&h);
    if name.is_empty() {
        return bad("is empty", form().into());
    }
    if name
        .trim_matches(['[', ']'])
        .parse::<std::net::IpAddr>()
        .is_ok()
    {
        return bad(
            "is an IP address",
            "write the name of the host; the proxy allows no addresses".into(),
        );
    }
    if name.contains('/') {
        return bad(
            "is a URL or has a path",
            "write only the name of the host, without https:// and without a path".into(),
        );
    }
    if name.contains(':') {
        return bad(
            "has a port",
            "write only the name; the proxy allows port 443 only".into(),
        );
    }
    if let Some(domain) = name.strip_prefix("*.") {
        return bad(
            "has a *",
            format!(
                "write {} for the domain and all its subdomains",
                quoted(&format!(".{domain}"))
            ),
        );
    }
    let labels: Vec<&str> = name.split('.').collect();
    let label = re!("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$");
    // no top-level domain has only digits, but addresses such as 127.1 do
    let number = labels.last().is_some_and(|l| re!("^[0-9]+$").is_match(l));
    if name.len() > 253 || number || !labels.iter().all(|l| label.is_match(l)) {
        return bad("is not a host name", form().into());
    }
    if labels.len() < 2 {
        return bad("has no domain", form().into());
    }
    Ok(h)
}

/// The one host of `entry` in small letters; a domain with its subdomains is none
pub fn exact(entry: &str) -> Result<String, Message> {
    let h = host(entry)?;
    if h.starts_with('.') {
        return Err((
            format!("host {} has a leading dot", quoted(entry)),
            "name each host; a login is not for a whole domain".into(),
        ));
    }
    Ok(h)
}

/// True when `host` matches everything that `other` matches
fn covers(host: &str, other: &str) -> bool {
    match host.strip_prefix('.') {
        Some(domain) => other == domain || other.ends_with(host),
        None => host == other,
    }
}

/// A list without the hosts that another entry covers: Squid stops on them
pub fn reduced(hosts: Vec<String>) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for h in hosts {
        if !out.iter().any(|o| covers(o, &h)) {
            out.retain(|o| !covers(&h, o));
            out.push(h);
        }
    }
    out
}

/// The hosts, or a problem per wrong entry, each with the number of its entry
/// from 1
fn all<'a>(
    entries: impl Iterator<Item = (usize, &'a str)>,
) -> Result<Vec<String>, Vec<(usize, Message)>> {
    let (mut hosts, mut problems) = (Vec::new(), Vec::new());
    for (n, entry) in entries {
        match host(entry) {
            Ok(h) => hosts.push(h),
            Err(m) => problems.push((n, m)),
        }
    }
    if problems.is_empty() {
        Ok(reduced(hosts))
    } else {
        Err(problems)
    }
}

/// The hosts of the key allowed_hosts, which has one entry per line; an empty
/// value is an empty list, which allows no host
pub fn from_key(value: &str) -> Result<Vec<String>, Vec<Message>> {
    all(value.lines().enumerate()).map_err(|p| p.into_iter().map(|(_, m)| m).collect())
}

/// The hosts of a file with one host per line, blank lines, and # comments. A
/// problem has the number of its line
pub fn from_file(text: &str) -> Result<Vec<String>, Vec<(usize, Message)>> {
    let lines = text.lines().enumerate().filter_map(|(i, l)| {
        let l = l.split('#').next().unwrap_or_default().trim();
        (!l.is_empty()).then_some((i + 1, l))
    });
    all(lines)
}

/// The text of the file for Squid
pub fn file_text(hosts: &[String]) -> String {
    let mut text = "# Made by sbxctr from its config files; do not edit\n".to_string();
    for h in hosts {
        text += h;
        text.push('\n');
    }
    text
}

/// The lines of the example for allowed_hosts: a comment per tool, and its hosts
pub fn example() -> impl Iterator<Item = &'static str> {
    // the first comment is about the file itself
    EXAMPLE.lines().skip_while(|l| !l.starts_with("# VS Code"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list(hosts: &[&str]) -> Vec<String> {
        from_key(&hosts.join("\n")).unwrap()
    }

    #[test]
    fn hosts_and_domains_are_taken() {
        let long = format!("{}.example.org", "a".repeat(63));
        for ok in [
            "github.com",
            ".npmjs.org",
            "a-b.c1.io",
            "1.example.org",
            "xn--bcher-kva.example",
            &long,
        ] {
            assert_eq!(list(&[ok]), [ok]);
        }
        assert_eq!(list(&["API.GitHub.com"]), ["api.github.com"]);
    }

    #[test]
    fn other_entries_are_named_with_a_fix() {
        let (label, name) = ("a".repeat(64) + ".org", "a.".repeat(126) + "org");
        for (entry, why) in [
            ("", "is empty"),
            (".", "is empty"),
            ("https://github.com/", "is a URL or has a path"),
            ("github.com/a", "is a URL or has a path"),
            ("github.com:443", "has a port"),
            ("*.github.com", "has a *"),
            ("192.168.1.10", "is an IP address"),
            ("::1", "is an IP address"),
            ("[::1]", "is an IP address"),
            ("127.1", "is not a host name"),
            ("com", "has no domain"),
            (".com", "has no domain"),
            ("localhost", "has no domain"),
            ("..github.com", "is not a host name"),
            ("github..com", "is not a host name"),
            ("github.com.", "is not a host name"),
            ("-a.org", "is not a host name"),
            ("a-.org", "is not a host name"),
            ("a_b.org", "is not a host name"),
            ("a.*.org", "is not a host name"),
            ("bücher.example", "is not a host name"),
            ("a.org b.org", "is not a host name"),
            (" a.org", "is not a host name"),
            ("a.org\t", "is not a host name"),
            ("a.org # x", "is not a host name"),
            ("\"/etc/passwd\"", "is a URL or has a path"),
            ("-i", "is not a host name"),
            (&label, "is not a host name"),
            (&name, "is not a host name"),
        ] {
            let (msg, hint) = host(entry).unwrap_err();
            assert_eq!(msg, format!("host {} {why}", quoted(entry)));
            assert!(!hint.is_empty());
        }
        let (_, hint) = host("*.github.com").unwrap_err();
        assert_eq!(
            hint,
            "write '.github.com' for the domain and all its subdomains"
        );
    }

    #[test]
    fn every_wrong_entry_is_reported() {
        let p = from_key("a.org\nb\nc.org\nd").unwrap_err();
        let text: Vec<&str> = p.iter().map(|m| m.0.as_str()).collect();
        assert_eq!(text, ["host 'b' has no domain", "host 'd' has no domain"]);
        let p = from_file("# x\n\na.org # y\n  b\n").unwrap_err();
        assert_eq!(p.len(), 1);
        assert_eq!((p[0].0, p[0].1.0.as_str()), (4, "host 'b' has no domain"));
    }

    #[test]
    fn covered_hosts_are_left_out() {
        assert_eq!(list(&["a.org", "A.org"]), ["a.org"]);
        assert_eq!(list(&["a.org", "x.org", ".a.org"]), ["x.org", ".a.org"]);
        assert_eq!(list(&[".a.org", "b.a.org", ".b.a.org"]), [".a.org"]);
        assert_eq!(list(&[".a.org", "ba.org"]), [".a.org", "ba.org"]);
        assert_eq!(list(&["a.org", "b.a.org"]), ["a.org", "b.a.org"]);
    }

    #[test]
    fn a_file_has_comments_and_other_line_ends() {
        let hosts = from_file("# x\r\n\r\n .a.org \r\nb.org# y\r\n").unwrap();
        assert_eq!(hosts, [".a.org", "b.org"]);
        assert_eq!(from_file(&file_text(&hosts)).unwrap(), hosts);
    }

    #[test]
    fn an_empty_list_stays_empty() {
        assert!(from_key("").unwrap().is_empty());
        assert!(from_file("# nothing\n").unwrap().is_empty());
        assert!(file_text(&[]).lines().all(|l| l.starts_with('#')));
    }

    #[test]
    fn the_example_is_valid_and_has_no_covered_host() {
        let hosts = example().filter(|l| !l.starts_with('#'));
        assert_eq!(from_file(EXAMPLE).unwrap(), hosts.collect::<Vec<_>>());
    }

    #[test]
    fn the_proxy_image_opens_no_host() {
        let image = include_str!("../images/proxy/allowed-hosts");
        assert_eq!(from_file(image).unwrap(), ["none.invalid"]);
    }
}
