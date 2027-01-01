//! 'cred install' and 'cred remove' (AD-108): credential files from a Git repository.
//! Those of the community are in a folder of their own, and get a name of their own here,
//! so that none of them ever gets the secret that belongs to another file

use similar::TextDiff;

use crate::app::{App, prog};
use crate::cli::{CredInstallArgs, CredNamesArgs};
use crate::config::user_config_path;
use crate::cred::{document, effect, unknown, write_private};
use crate::credentials::{Place, lines, parse, reserved};
use crate::definitions::{self, Definition, File, is_name};
use crate::error::{IoContext, Result, fail_hint, usage, usage_hint};
use crate::fetch::{self, Files};
use crate::proxy::agent_can_write;
use crate::sys;
use crate::ui::{Kind, errln, wrap};

/// The folders of the repository: the files of the project, and those of the community
const MAIN: &str = "credentials";
const CONTRIB: &str = "credentials-contrib";
/// The end of the name of a file of the community on this computer
const ENDING: &str = "-contrib";

/// Whether the file is on this computer
#[derive(PartialEq, Eq)]
enum State {
    New,
    Changed,
    Same,
}

/// A credential file of the repository
struct Offer {
    /// Its name on this computer
    name: String,
    contrib: bool,
    text: String,
    script: Option<Vec<u8>>,
    file: File,
}

/// The name on this computer of the file `name` of the repository
fn local(name: &str, contrib: bool) -> String {
    match contrib {
        true => format!("{name}{ENDING}"),
        false => name.into(),
    }
}

/// The names of the credential files in a folder of the repository
fn names(files: &Files) -> Vec<&str> {
    let names = files.keys().filter_map(|f| f.strip_suffix(".toml"));
    let mut names: Vec<&str> = names.filter(|n| is_name(n)).collect();
    names.sort_unstable();
    names
}

fn offer(name: &str, contrib: bool, files: &Files) -> Result<Offer, crate::ui::Message> {
    let folder = if contrib { CONTRIB } else { MAIN };
    let place = format!("{folder}/{name}.toml");
    let here = local(name, contrib);
    if !contrib && name.ends_with(ENDING) {
        return Err((
            format!("the name of {place} ends with {ENDING}"),
            format!("only files of {CONTRIB}/ have this ending here; its author must rename it"),
        ));
    }
    if !is_name(&here) {
        return Err((
            format!("the name of {place} is too long"),
            "its author must choose a shorter one".into(),
        ));
    }
    let text = files.get(&format!("{name}.toml")).cloned();
    let text = String::from_utf8(text.unwrap_or_default());
    let text = text.map_err(|_| (format!("{place} holds no text"), String::new()))?;
    let mut script = None;
    let file = definitions::parse(&here, &place, &text, || {
        script = files.get(name).cloned();
        script.clone().ok_or_else(|| {
            (
                format!("the script {folder}/{name} is missing in the repository"),
                "its author must add it".into(),
            )
        })
    })?;
    Ok(Offer {
        name: here,
        contrib,
        text,
        script,
        file,
    })
}

/// The path of a credential file on this computer, and of its script, which is next to
/// the file itself and not next to a link to it
fn paths(name: &str) -> (String, String) {
    let file = format!("{}/{name}.toml", definitions::available());
    let real = sys::real(&file);
    let script = real.strip_suffix(".toml").unwrap_or(&real).to_string();
    (file, script)
}

/// Prints a text that the user must judge. A line can look different from what it says
/// with characters that have no width, or that turn it around, so all but ASCII is
/// shown by its number
fn review(text: &str) {
    let shown = |c: char| match c {
        '\n' | '\t' | ' '..='~' => c.to_string(),
        c => c.escape_unicode().to_string(),
    };
    for l in text.chars().map(shown).collect::<String>().lines() {
        errln(&format!("    {l}"));
    }
}

impl Offer {
    fn state(&self) -> State {
        let (file, script) = paths(&self.name);
        let Ok(text) = std::fs::read(&file) else {
            return State::New;
        };
        let same = text == self.text.as_bytes()
            && self.script.as_deref()
                == self
                    .script
                    .as_ref()
                    .and(std::fs::read(script).ok())
                    .as_deref();
        if same { State::Same } else { State::Changed }
    }

    /// What the user must know before the question: a new file as a whole, as it can also
    /// set variables of programs in the agent, or what changes in an old one
    fn show(&self, state: &State) {
        let old = std::fs::read_to_string(paths(&self.name).0).unwrap_or_default();
        if *state == State::New {
            review(&self.text);
        } else if old != self.text {
            errln("  The changes of the file, which also replace your own:");
            let diff = TextDiff::from_lines(&old, &self.text);
            review(&diff.unified_diff().context_radius(1).to_string());
        }
        let Some(script) = &self.script else {
            if self.had_script() {
                errln("  Its old script is removed.");
            }
            return;
        };
        errln("  This script runs in the agent after each start:");
        match std::str::from_utf8(script) {
            Ok(text) => review(text),
            Err(_) => review(&format!("a program of {} bytes, not a text", script.len())),
        }
    }

    /// Whether the file on this computer has a script, and not only a neighbour of this
    /// name
    fn had_script(&self) -> bool {
        let old = std::fs::read_to_string(paths(&self.name).0).unwrap_or_default();
        let old = definitions::parse(&self.name, "", &old, || Ok(Vec::new()));
        old.is_ok_and(|f| f.login().is_some_and(|d| d.script.is_some()))
    }

    fn write(&self) -> Result<()> {
        let (file, script) = paths(&self.name);
        match &self.script {
            Some(s) => write_private(&script, s)?,
            None if self.had_script() && sys::is_file(&script) => {
                std::fs::remove_file(&script).or_fail(format!("cannot remove {script}"))?
            }
            None => {}
        }
        write_private(&file, self.text.as_bytes())
    }
}

impl App {
    /// The files of both folders of the repository
    fn offered(&mut self) -> Result<[Files; 2]> {
        let repo = self.setting("proxy.credentials", "repo");
        let branch = self.setting("proxy.credentials", "branch");
        let config = user_config_path();
        let hint = format!("check repo and branch in [proxy.credentials] of {config}");
        let src = fetch::check_source(&self.root, &repo, &branch, ["repo", "branch"])?;
        self.ui.working(&src.url, "Fetching", &branch);
        let mut all = fetch::read_folders(&src, hint, &[MAIN, CONTRIB])?;
        let (contrib, main) = (all.pop().unwrap_or_default(), all.pop().unwrap_or_default());
        if names(&main).is_empty() && names(&contrib).is_empty() {
            return Err(fail_hint(
                format!("there are no credential files in {} at {branch}", src.url),
                format!(
                    "set branch in [proxy.credentials] of {config}, such as branch = \"feat/rust-port\""
                ),
            ));
        }
        Ok([main, contrib])
    }

    pub fn cred_install(&mut self, a: &CredInstallArgs, place: &Place) -> Result<()> {
        if a.args.is_empty() {
            return self.cred_offers(a);
        }
        if a.all {
            return Err(usage_hint(
                "--all only lists the files, and takes no name",
                "leave --all out; --contrib installs a file of the community",
            ));
        }
        if !a.args.iter().all(|n| is_name(n)) {
            return Err(usage_hint(
                "this is not the name of a credential",
                format!("run '{} cred install' to see the names", prog()),
            ));
        }
        let files = &self.offered()?[usize::from(a.contrib)];
        let mut all: Vec<Offer> = Vec::new();
        for n in &a.args {
            if !names(files).contains(&n.as_str()) {
                return Err(not_offered(a.contrib));
            }
            let offer = offer(n, a.contrib, files)?;
            if !all.iter().any(|o| o.name == offer.name) {
                all.push(offer);
            }
        }
        let mut written = vec![definitions::available(), place.enabled.clone()];
        for o in &all {
            // also where a link leads
            let (file, script) = paths(&o.name);
            written.extend([file, script]);
        }
        for path in &written {
            if agent_can_write(&self.root, path) {
                return Err(fail_hint(
                    format!("{path} is writable by the agent"),
                    "move it out of mnt-workspaces/ and mnt-home/",
                ));
            }
        }
        self.install_offers(all, a, place)
    }

    /// 'cred install' without a name
    fn cred_offers(&mut self, a: &CredInstallArgs) -> Result<()> {
        let all = self.offered()?;
        let mut shown = false;
        for (files, contrib) in all.iter().zip([false, true]) {
            if !a.all && contrib != a.contrib {
                continue;
            }
            for n in names(files) {
                shown = true;
                let source = match (a.all, contrib) {
                    (false, _) => "",
                    (_, false) => "main; ",
                    (_, true) => "contrib; ",
                };
                match offer(n, contrib, files) {
                    Ok(o) => {
                        let (kind, word) = match o.state() {
                            State::New => (Kind::Skip, "Available"),
                            State::Changed => (Kind::Warn, "Changed"),
                            State::Same => (Kind::Ok, "Installed"),
                        };
                        let login = match o.file {
                            File::Login(_) => "with a login",
                            File::Open(_) => "no login",
                        };
                        let details = format!("{source}{}; {login}", effect(&o.file));
                        self.ui.line(kind, n, word, &details, "");
                    }
                    Err((msg, hint)) => self.ui.line(Kind::Warn, n, "Error", &msg, &hint),
                }
            }
        }
        let option = if a.contrib { " --contrib" } else { "" };
        if !shown {
            let folder = if a.contrib { CONTRIB } else { MAIN };
            self.ui.line(
                Kind::Skip,
                &format!("{folder}/"),
                "Empty",
                "no files yet",
                "",
            );
        } else if !a.all {
            self.ui.print_hint(&format!(
                "run '{} cred install{option} <name>' to install one",
                prog()
            ));
        }
        self.ui.end();
        Ok(())
    }

    fn install_offers(
        &mut self,
        all: Vec<Offer>,
        a: &CredInstallArgs,
        place: &Place,
    ) -> Result<()> {
        let run = prog();
        // together with the enabled files, without the old ones of the same names
        let ours = |n: &String| all.iter().any(|o| o.name == *n);
        let mut logins: Vec<Definition> = Vec::new();
        for n in definitions::names(&place.enabled) {
            if !ours(&n) {
                logins.extend(definitions::load(&self.root, &place.enabled, &n)?.login());
            }
        }
        logins.extend(all.iter().filter_map(|o| o.file.clone().login()));
        self.ui
            .problems(&definitions::conflicts(&logins, &reserved()))?;
        for o in &all {
            let enabled = format!("{}/{}.toml", place.enabled, o.name);
            if sys::exists(&enabled) && sys::real(&enabled) != sys::real(&paths(&o.name).0) {
                return Err(fail_hint(
                    format!("{enabled} is another file, which would stay in use"),
                    format!(
                        "move it away, or install it yourself in {}",
                        definitions::available()
                    ),
                ));
            }
        }
        let (mut todo, mut done) = (Vec::new(), Vec::new());
        for o in all {
            let state = o.state();
            match state == State::Same && definitions::has(&place.enabled, &o.name) {
                true => done.push(o),
                false => todo.push((o, state)),
            }
        }
        for o in &done {
            self.ui
                .line(Kind::Skip, &o.name, "Installed", "it was already", "");
        }
        if todo.is_empty() {
            return Ok(());
        }
        // before the question, as without age the answer would be for nothing
        if todo.iter().any(|(o, _)| matches!(o.file, File::Login(_))) {
            self.check_age(place)?;
        }
        if !a.yes && !sys::stdin_is_tty() {
            return Err(fail_hint(
                "no terminal for the question; nothing was changed",
                format!(
                    "run the command again with --yes, after a look at the files with '{run} cred install'"
                ),
            ));
        }
        for (o, state) in &todo {
            let word = if *state == State::Changed {
                "Changed"
            } else {
                "New"
            };
            let mut details = effect(&o.file);
            if matches!(o.file, File::Login(_)) {
                details += ", with your login";
            }
            if o.contrib {
                details += "; from the community, so check it";
            }
            self.ui.line(Kind::Warn, &o.name, word, &details, "");
            self.ui.close_work();
            o.show(state);
        }
        if !a.yes && !self.ui.confirm("Install and enable? [y/N] ")? {
            return Ok(());
        }
        let logins = todo.iter().filter_map(|(o, _)| match &o.file {
            File::Login(d) => Some(d),
            File::Open(_) => None,
        });
        self.store_missing(&logins.collect::<Vec<_>>(), place)?;
        for (o, _) in &todo {
            o.write()?;
        }
        // last, so that a command that ends early leaves nothing enabled
        let names: Vec<&str> = todo.iter().map(|(o, _)| o.name.as_str()).collect();
        self.link_all(&names, place)?;
        for (o, _) in &todo {
            self.ui.ok(&o.name, "Installed", self.cred_scope());
        }
        self.ui.print_hint(&format!("run '{run} up' to apply it"));
        Ok(())
    }

    /// Asks for the secrets that the age file does not have
    fn store_missing(&mut self, logins: &[&Definition], place: &Place) -> Result<()> {
        if logins.is_empty() {
            return Ok(());
        }
        let text = self.age_text(place)?;
        let mut doc = document(place, &text)?;
        let stored = parse(&place.age_file, &text)?;
        let mut new = Vec::new();
        for d in logins {
            // a new version can need a user that the old one did not have
            if lines(std::slice::from_ref(*d), &stored, &place.age_file).is_ok() {
                let details = format!(
                    "the stored secret; '{} cred set {}' changes it",
                    prog(),
                    d.name
                );
                self.ui.line(Kind::Skip, &d.name, "Kept", &details, "");
            } else {
                self.ask_login(d, &mut doc, place)?;
                new.push(d.name.as_str());
            }
        }
        match new.is_empty() {
            true => Ok(()),
            false => self.seal(place, &doc.to_string(), &new.join(", ")),
        }
    }

    pub fn cred_remove(&mut self, a: &CredNamesArgs, place: &Place) -> Result<()> {
        if a.args.is_empty() {
            return Err(usage("credential required"));
        }
        let mut names: Vec<&str> = Vec::new();
        for n in &a.args {
            let there = |folder: &str| definitions::has(folder, n);
            if !is_name(n) || !(there(&definitions::available()) || there(&place.enabled)) {
                return Err(unknown());
            }
            if !names.contains(&n.as_str()) {
                names.push(n);
            }
        }
        // a file without a login has no secret; one that is not valid can have one
        let mut secret = Vec::new();
        for n in &names {
            if !matches!(self.any_definition(n, place), Ok(File::Open(_))) {
                secret.push(*n);
            }
        }
        // a project with its own proxy leaves the files that the shared one uses
        let shared = self.user_place();
        let kept =
            |n: &str| shared.enabled != place.enabled && definitions::has(&shared.enabled, n);
        if shared.age_file == place.age_file {
            secret.retain(|n| !kept(n));
        }
        if !a.yes {
            if !sys::stdin_is_tty() {
                return Err(fail_hint(
                    "no terminal for the question; nothing was changed",
                    format!("run '{} cred remove --yes {}'", prog(), names.join(" ")),
                ));
            }
            for n in &names {
                let what = match (kept(n), secret.contains(n)) {
                    (true, true) => "its secret; the file stays for the shared proxy",
                    (true, false) => "only for this project; the file stays for the shared proxy",
                    (false, true) => "its file, its script, and its secret",
                    (false, false) => "its file",
                };
                self.ui.line(Kind::Warn, n, "Remove", what, "");
            }
            self.ui.close_work();
            let mut text = "The files are for all projects: another one with its own proxy that uses them stops at its next 'up' until you run 'cred disable' there.".to_string();
            let agents = self.agents_of(&names)?;
            if !agents.is_empty() {
                text += &format!(
                    " The running proxy is made new, which interrupts the agents of these projects for a short time: {}",
                    agents.join(", ")
                );
            }
            errln(&wrap(&text, self.ui.columns(), 0, false));
            if !self.ui.confirm("Remove? [y/N] ")? {
                return Ok(());
            }
        }
        // first the login in the proxy: what follows can fail, as age asks
        self.disable(&names, true, place)?;
        if !secret.is_empty() && sys::resolves(&place.age_file) {
            self.forget(&secret, place)?;
        }
        let folder = definitions::available();
        for n in names {
            if kept(n) {
                self.ui.ok(n, "Removed", "for this project");
                continue;
            }
            // of a link, only the link goes
            let script = format!("{folder}/{n}");
            for p in [&script, &format!("{script}.toml")] {
                if sys::is_link(p) || sys::is_file(p) {
                    std::fs::remove_file(p).or_fail(format!("cannot remove {p}"))?;
                }
            }
            self.ui.ok(n, "Removed", "");
        }
        Ok(())
    }
}

/// The error for a name that the folder of the repository does not have. It is not
/// quoted, as it can be a secret
fn not_offered(contrib: bool) -> crate::error::Error {
    let (folder, option, other) = match contrib {
        true => (CONTRIB, " --contrib", "without --contrib"),
        false => (MAIN, "", "with --contrib"),
    };
    fail_hint(
        format!("there is no credential file with this name in {folder}/ of the repository"),
        format!(
            "run '{} cred install{option}' to see the names, or try it {other}; give no secret as an argument",
            prog()
        ),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn files(all: &[(&str, &str)]) -> Files {
        let all = all
            .iter()
            .map(|(n, t)| (n.to_string(), t.as_bytes().to_vec()));
        all.collect()
    }

    const LOGIN: &str = "format = 1\nprovision = true\n[inject]\nhosts = [\"a.org\"]\nheader = \"Authorization\"\nformat = \"Bearer {secret}\"\n";

    #[test]
    fn a_file_of_the_community_has_a_name_of_its_own() {
        let f = files(&[
            ("a.toml", LOGIN),
            ("a", "#!/bin/sh\n"),
            ("README.md", "x"),
            ("B!.toml", ""),
        ]);
        assert_eq!(names(&f), ["a"]);
        let (main, contrib) = (
            offer("a", false, &f).unwrap(),
            offer("a", true, &f).unwrap(),
        );
        assert_eq!(
            (main.name.as_str(), contrib.name.as_str()),
            ("a", "a-contrib")
        );
        assert_eq!(contrib.script.unwrap(), b"#!/bin/sh\n");
        assert_eq!(contrib.file.login().unwrap().name, "a-contrib");
    }

    #[test]
    fn a_wrong_file_of_the_repository_names_its_place() {
        let long = "a".repeat(28);
        let f = files(&[
            ("a.toml", LOGIN),
            ("new.toml", "format = 2\n"),
            (&format!("{long}.toml"), LOGIN),
        ]);
        let error = |n: &str, c| offer(n, c, &f).err().unwrap().0;
        assert_eq!(
            error("a", true),
            "the script credentials-contrib/a is missing in the repository"
        );
        assert!(error("new", false).starts_with("credentials/new.toml: format 2 is newer"));
        assert!(error(&long, true).ends_with("is too long"));
        // it would get the name, and so the secret, of a file of the community
        let f = files(&[("b-contrib.toml", "")]);
        let (msg, _) = offer("b-contrib", false, &f).err().unwrap();
        assert!(msg.ends_with("ends with -contrib"));
    }
}
