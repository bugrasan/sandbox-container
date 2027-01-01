//! The commands of `cred`: which credential files are enabled, and their secrets in
//! the age file (AD-102). They change only files, and up brings a change into the
//! proxy; only disable, and remove and cleanup through it, make a running proxy new

use std::io::Write;
use std::os::unix::fs::PermissionsExt;

use toml_edit::{DocumentMut, Item, Table, value};

use crate::age;
use crate::app::{App, prog};
use crate::cli::{CredCleanupArgs, CredCmd, CredListArgs, CredNamesArgs};
use crate::container::{AGENT, Found, Kept, PROXY};
use crate::credentials::{
    Credentials, Held, Place, Secrets, files_in, is_secret, lines, parse, reserved, uses,
};
use crate::definitions::{self, Definition, File, USER_HINT};
use crate::error::{Error, IoContext, Result, fail, fail_hint, usage, usage_hint};
use crate::isolation::isolation_of;
use crate::ssh::container_has_sshd;
use crate::sys;
use crate::ui::{Kind, errln, wrap};

/// The error for a name that no file has. It is not quoted, as it can be the secret:
/// somebody forgot the name, and a token can look like one
pub fn unknown() -> Error {
    fail_hint(
        "there is no credential with this name",
        format!(
            "run '{} cred list' to see the names; give no secret as an argument",
            prog()
        ),
    )
}

/// The one name among the arguments; for the same reason, no error quotes one
fn one_name(args: &[String]) -> Result<&str> {
    match args {
        [name] if definitions::is_name(name) => Ok(name),
        [] => Err(usage("credential required")),
        [_] => Err(usage_hint(
            "this is not the name of a credential",
            format!("run '{} cred list' to see the names", prog()),
        )),
        _ => Err(usage_hint(
            "unexpected argument after the credential",
            "give no secret as an argument: 'cred set' asks for it, or reads it from stdin",
        )),
    }
}

/// The one name among the arguments, which must have a file
fn known<'a>(args: &'a [String], place: &Place) -> Result<&'a str> {
    let name = one_name(args)?;
    let there = |folder: &str| definitions::has(folder, name);
    match there(&place.enabled) || there(&definitions::available()) {
        true => Ok(name),
        false => Err(unknown()),
    }
}

/// The names among the arguments, each once; each must have a file
fn known_all<'a>(args: &'a [String], place: &Place) -> Result<Vec<&'a str>> {
    if args.is_empty() {
        return Err(usage("credential required"));
    }
    let mut names: Vec<&str> = Vec::new();
    for a in args {
        let name = known(std::slice::from_ref(a), place)?;
        if !names.contains(&name) {
            names.push(name);
        }
    }
    Ok(names)
}

/// What an enabled file does, for the one who enables it
pub fn effect(file: &File) -> String {
    let opens = format!("opens {}", file.hosts().join(", "));
    match file {
        File::Login(d) if d.script.is_some() => format!("{opens}; runs its script in the agent"),
        _ => opens,
    }
}

/// Where the link of an enabled file leads: short between neighbours, so that both
/// folders can move together; one of them can be a link to another place
fn link_target(name: &str, place: &Place) -> String {
    let available = definitions::available();
    let near = |p: &str| sys::parent(&sys::real(p));
    match near(&available) == near(&place.enabled) {
        true => format!("../{}/{name}.toml", sys::basename(&sys::real(&available))),
        false => format!("{available}/{name}.toml"),
    }
}

/// What cleanup read from the age file
#[derive(Default)]
struct Stored {
    /// As it was on the disk, to see a change
    sealed: Vec<u8>,
    text: String,
    /// Those without a credential file
    names: Vec<String>,
}

impl App {
    pub fn cred(&mut self, cmd: &CredCmd) -> Result<()> {
        self.load_config()?;
        self.check_credential_keys()?;
        let place = self.credential_place();
        match cmd {
            CredCmd::List(a) => self.cred_list(a, &place),
            CredCmd::Set(a) => self.cred_set(known(&a.args, &place)?, &place),
            CredCmd::Install(a) => self.cred_install(a, &place),
            CredCmd::Remove(a) => self.cred_remove(a, &place),
            // also one without a file
            CredCmd::Unset(a) => self.cred_unset(one_name(&a.args)?, &place),
            CredCmd::Enable(a) => self.cred_enable(a, &place),
            CredCmd::Disable(a) => self.disable(&known_all(&a.args, &place)?, a.yes, &place),
            CredCmd::Cleanup(a) => self.cred_cleanup(a, &place),
            CredCmd::Provision(a) if a.args.is_empty() => self.cred_provision(None),
            CredCmd::Provision(a) => self.cred_provision(Some(known(&a.args, &place)?)),
        }
    }

    /// Whom enable and disable are for, when it is one project
    pub fn cred_scope(&self) -> &'static str {
        match self.own_credentials() {
            true => "for this project",
            false => "",
        }
    }

    /// The definition `name`: the enabled file, else the available one
    pub fn any_definition(&self, name: &str, place: &Place) -> Result<File> {
        let folder = match definitions::has(&place.enabled, name) {
            true => place.enabled.clone(),
            false => definitions::available(),
        };
        Ok(definitions::load(&self.root, &folder, name)?)
    }

    /// The text of the age file; empty when there is none
    pub fn age_text(&mut self, place: &Place) -> Result<String> {
        self.check_age(place)?;
        // a link that leads to nothing is no file yet
        match sys::resolves(&place.age_file) {
            true => age::decrypt(&place.age_file, place.identity.as_deref()),
            false => Ok(String::new()),
        }
    }

    fn cred_list(&mut self, a: &CredListArgs, place: &Place) -> Result<()> {
        let available = definitions::available();
        let mut names = definitions::names(&available);
        names.extend(definitions::names(&place.enabled));
        names.sort();
        names.dedup();
        let secrets: Option<Secrets> = match a.check {
            true => Some(parse(&place.age_file, &self.age_text(place)?)?),
            false => None,
        };
        if names.is_empty() {
            let details = "no credential files";
            let hint = "copy one there; see 'Credential files' in INSTRUCTIONS.md";
            self.ui.line(Kind::Skip, &available, "Empty", details, hint);
        }
        for n in &names {
            let enabled = definitions::has(&place.enabled, n);
            let d = match self.any_definition(n, place) {
                Ok(d) => d,
                Err(e) => {
                    let Error::Fail { msg, hint, .. } = e else {
                        return Err(e);
                    };
                    let hint = hint.unwrap_or_default();
                    self.ui.line(Kind::Warn, n, "Error", &msg, &hint);
                    continue;
                }
            };
            let mut details = d.hosts().join(", ");
            if let File::Open(_) = d {
                details += "; no login";
            } else if let Some(s) = &secrets {
                let stored = match s.contains_key(n) {
                    true => "stored",
                    false => "not stored",
                };
                details += &format!("; {stored}");
            }
            let (kind, word) = match enabled {
                true => (Kind::Ok, "Enabled"),
                false => (Kind::Skip, "Disabled"),
            };
            self.ui.line(kind, n, word, &details, "");
        }
        self.ui.end();
        Ok(())
    }

    /// Asks for the login of `d` and puts it into the text of the age file
    pub fn ask_login(
        &mut self,
        d: &Definition,
        doc: &mut DocumentMut,
        place: &Place,
    ) -> Result<()> {
        let name = &d.name;
        // a comment above the section stays
        let mut entry = Table::new();
        if let Some(old) = doc.get(name).and_then(Item::as_table) {
            entry.clone_from(old);
            entry.clear();
        }
        if d.is_basic() {
            let default = d.user.as_deref();
            let shown = default.map(|u| format!(" [{u}]")).unwrap_or_default();
            let user = self.ui.ask(&format!("User for {name}{shown}: "))?;
            if !user.is_empty() {
                entry["user"] = value(user);
            } else if default.is_none() {
                return Err(fail_hint(format!("{name} needs a user"), USER_HINT));
            }
        }
        let secret = age::ask_secret(&format!("Secret for {name} (not shown): "))?;
        if !is_secret(&secret) {
            return Err(fail_hint(
                "this is not a secret",
                "a token or password is one line and not empty; run the command again",
            ));
        }
        entry["secret"] = value(secret);
        doc[name.as_str()] = Item::Table(entry);
        let new = doc.to_string();
        // the same check as in up, before the old file is gone
        let file = &place.age_file;
        lines(std::slice::from_ref(d), &parse(file, &new)?, file)?;
        Ok(())
    }

    fn cred_set(&mut self, name: &str, place: &Place) -> Result<()> {
        let Some(d) = self.any_definition(name, place)?.login() else {
            return Err(fail_hint(
                format!("{name} only opens hosts and has no login"),
                format!("run '{0} cred enable {name}', then '{0} up'", prog()),
            ));
        };
        let old = self.age_text(place)?;
        let mut doc = document(place, &old)?;
        self.ask_login(&d, &mut doc, place)?;
        let new = doc.to_string();
        self.seal(place, &new, name)?;
        let run = prog();
        self.ui
            .print_hint(&match definitions::has(&place.enabled, name) {
                true => format!("run '{run} up' to give it to the proxy"),
                false => format!("run '{run} cred enable {name}', then '{run} up'"),
            });
        Ok(())
    }

    fn cred_unset(&mut self, name: &str, place: &Place) -> Result<()> {
        if !self.forget(&[name], place)? {
            let there = |folder: &str| definitions::has(folder, name);
            if !there(&place.enabled) && !there(&definitions::available()) {
                return Err(unknown());
            }
            let details = format!("no credential for {name}");
            self.ui
                .line(Kind::Skip, &place.age_file, "Unchanged", &details, "");
        } else if definitions::has(&place.enabled, name) {
            let run = prog();
            self.ui
                .print_hint(&format!("run '{run} cred disable {name}', then '{run} up'"));
        }
        Ok(())
    }

    /// Removes secrets from the age file, and returns whether it had one of them
    pub fn forget(&mut self, names: &[&str], place: &Place) -> Result<bool> {
        let old = self.age_text(place)?;
        self.forget_in(&old, names, place)
    }

    /// The same, when `old` is the text of the age file already
    fn forget_in(&mut self, old: &str, names: &[&str], place: &Place) -> Result<bool> {
        let mut doc = document(place, old)?;
        let file = &place.age_file;
        let gone: Vec<&str> = names
            .iter()
            .copied()
            .filter(|n| doc.remove(n).is_some())
            .collect();
        if gone.is_empty() {
            return Ok(false);
        }
        let gone = gone.join(", ");
        if doc.is_empty() {
            std::fs::remove_file(sys::real(file)).or_fail(format!("cannot remove {file}"))?;
            self.ui.ok(file, "Removed", &gone);
        } else {
            self.seal(place, &doc.to_string(), &gone)?;
        }
        Ok(true)
    }

    /// Encrypts the text and replaces the age file
    pub fn seal(&mut self, place: &Place, text: &str, name: &str) -> Result<()> {
        let sealed = age::encrypt(text, place.identity.as_deref())?;
        let word = match sys::resolves(&place.age_file) {
            true => "Updated",
            false => "Created",
        };
        write_private(&place.age_file, &sealed)?;
        self.ui.ok(&place.age_file, word, name);
        Ok(())
    }

    /// Makes the links of files that are not enabled yet: all of them, or none
    pub fn link_all(&mut self, names: &[&str], place: &Place) -> Result<()> {
        sys::mkdir(&place.enabled)?;
        let mut done: Vec<String> = Vec::new();
        for name in names
            .iter()
            .filter(|n| !definitions::has(&place.enabled, n))
        {
            let link = format!("{}/{name}.toml", place.enabled);
            if let Err(e) = std::os::unix::fs::symlink(link_target(name, place), &link) {
                for l in &done {
                    let _ = std::fs::remove_file(l);
                }
                return Err(e).or_fail(format!("cannot create {link}"));
            }
            done.push(link);
        }
        Ok(())
    }

    /// Puts links into the folder of the enabled files, when all files fit together
    fn cred_enable(&mut self, a: &CredNamesArgs, place: &Place) -> Result<()> {
        let mut new = Vec::new();
        for name in known_all(&a.args, place)? {
            let file = self.any_definition(name, place)?;
            match definitions::has(&place.enabled, name) {
                true => self
                    .ui
                    .line(Kind::Skip, name, "Enabled", "it was already", ""),
                false => new.push((name, file)),
            }
        }
        if new.is_empty() {
            return Ok(());
        }
        let mut all: Vec<File> = new.iter().map(|(_, f)| f.clone()).collect();
        for n in definitions::names(&place.enabled) {
            all.push(definitions::load(&self.root, &place.enabled, &n)?);
        }
        let all: Vec<Definition> = all.into_iter().filter_map(File::login).collect();
        self.ui
            .problems(&definitions::conflicts(&all, &reserved()))?;
        // the files can come from somebody else, and the agent can send data there
        let run = prog();
        if !a.yes {
            if !sys::stdin_is_tty() {
                return Err(fail_hint(
                    "no terminal for the question; nothing was changed",
                    format!("run '{run} cred enable --yes {}'", a.args.join(" ")),
                ));
            }
            for (name, file) in &new {
                self.ui.line(Kind::Warn, name, "New", &effect(file), "");
            }
            self.ui.close_work();
            if !self.ui.confirm("Enable? [y/N] ")? {
                return Ok(());
            }
        }
        let names: Vec<&str> = new.iter().map(|(n, _)| *n).collect();
        self.link_all(&names, place)?;
        let scope = self.cred_scope();
        for (name, file) in &new {
            let effect = effect(file);
            let details = match scope {
                "" => effect,
                scope => format!("{scope}; {effect}"),
            };
            self.ui.ok(name, "Enabled", &details);
        }
        let logins = new.iter().filter(|(_, f)| matches!(f, File::Login(_)));
        let logins: Vec<String> = logins
            .map(|(n, _)| format!("'{run} cred set {n}'"))
            .collect();
        self.ui.print_hint(&match logins.is_empty() {
            true => format!("run '{run} up' to apply it"),
            false => format!(
                "run '{run} up' to apply it, after {} if it has no secret yet",
                logins.join(" and ")
            ),
        });
        Ok(())
    }

    /// Removes links, and applies that at once to the proxy that runs. The secrets
    /// stay in the age file
    pub fn disable(&mut self, names: &[&str], yes: bool, place: &Place) -> Result<()> {
        let link = |name: &str| format!("{}/{name}.toml", place.enabled);
        let enabled = |name: &str| definitions::has(&place.enabled, name);
        for name in names.iter().filter(|n| enabled(n)) {
            if !sys::is_link(link(name)) {
                return Err(fail_hint(
                    format!("{} is a file, not a link", link(name)),
                    format!("move it to {} yourself", definitions::available()),
                ));
            }
        }
        // a file that is not valid must not keep another one from being disabled
        let load = |n: &String| definitions::load(&self.root, &place.enabled, n).ok();
        let all = definitions::names(&place.enabled);
        let before = all.iter().filter_map(load).filter_map(File::login);
        let before = Credentials::of(before.collect(), place.clone());
        let mut failed = Ok(());
        for name in names {
            if !enabled(name) {
                self.ui
                    .line(Kind::Skip, name, "Disabled", "it was not enabled", "");
                continue;
            }
            failed =
                std::fs::remove_file(link(name)).or_fail(format!("cannot remove {}", link(name)));
            if failed.is_err() {
                break;
            }
            self.ui.ok(name, "Disabled", self.cred_scope());
        }
        let done = self.close_at_once(names, &before, yes);
        failed.and(done)
    }

    /// Removes dead links, and secrets and logins whose credential file is gone
    fn cred_cleanup(&mut self, a: &CredCleanupArgs, place: &Place) -> Result<()> {
        let available = definitions::available();
        // a folder that is away for a moment must not cost the secrets
        let folders = [place.enabled.clone(), self.user_place().enabled];
        let mut away = folders.iter().filter(|f| sys::exists(f) && !sys::is_dir(f));
        let away = match sys::is_dir(&available) {
            true => away.next(),
            false => Some(&available),
        };
        let has_age = sys::resolves(&place.age_file);
        if let Some(folder) = away.filter(|_| has_age) {
            return Err(fail_hint(
                format!("{folder} is not there; nothing was changed"),
                "bring the folder back, or create it: without it, secrets look unused",
            ));
        }
        let link = |folder: &str, n: &str| format!("{folder}/{n}.toml");
        // a link to another place stays, as that can be away for a moment too
        let home = sys::real(&available);
        let is_dead = |link: &str| {
            sys::is_link(link) && !sys::resolves(link) && sys::parent(&sys::real(link)) == home
        };
        let mut dead = definitions::names(&place.enabled);
        dead.retain(|n| is_dead(&link(&place.enabled, n)));
        // a file of yours can also be in a folder of enabled ones, and both places can
        // have the same age file
        let unused = |n: &String| {
            let mut links = folders.iter().map(|f| link(f, n));
            !definitions::has(&available, n) && links.all(|l| !sys::exists(&l) || is_dead(&l))
        };
        let mut used = self.files_of_proxy()?;
        used.retain(|n| {
            let there = |folder: &str| definitions::has(folder, n);
            dead.contains(n) || !there(&available) && !there(&place.enabled)
        });
        let mut out = [dead.as_slice(), &used].concat();
        out.sort();
        out.dedup();

        // --force shows no list, so a login goes even when age fails then
        let mut stored = None;
        if !a.force {
            let found = self.stored(place, &unused)?;
            let secrets = &found.names;
            let mut all = [out.as_slice(), secrets].concat();
            all.sort();
            all.dedup();
            if !all.is_empty() && !self.ask_cleanup(&all, &dead, secrets, &used)? {
                return Ok(());
            }
            stored = Some(found);
        }
        // first the login in the proxy, as with remove
        if !out.is_empty() {
            let out: Vec<&str> = out.iter().map(String::as_str).collect();
            self.disable(&out, true, place)?;
        }
        let stored = match stored {
            Some(s) => s,
            None => self.stored(place, &unused)?,
        };
        if !stored.names.is_empty() {
            // another command can have changed it since the question
            if std::fs::read(&place.age_file).ok().as_ref() != Some(&stored.sealed) {
                return Err(fail_hint(
                    format!("{} has changed; its secrets stay", place.age_file),
                    format!("run '{} cred cleanup' again", prog()),
                ));
            }
            let names: Vec<&str> = stored.names.iter().map(String::as_str).collect();
            self.forget_in(&stored.text, &names, place)?;
        } else if out.is_empty() {
            let details = "nothing to remove";
            self.ui
                .line(Kind::Skip, "credentials", "Unchanged", details, "");
        }
        Ok(())
    }

    /// The age file with the names that `unused` picks; without one, age is not needed
    fn stored(&mut self, place: &Place, unused: &dyn Fn(&String) -> bool) -> Result<Stored> {
        let file = &place.age_file;
        if !sys::resolves(file) {
            return Ok(Stored::default());
        }
        let sealed = std::fs::read(file).or_fail(format!("cannot read {file}"))?;
        let text = self.age_text(place)?;
        let names = parse(file, &text)?.into_keys().filter(unused).collect();
        Ok(Stored {
            sealed,
            text,
            names,
        })
    }

    /// Shows what cleanup removes, and asks
    fn ask_cleanup(
        &mut self,
        all: &[String],
        dead: &[String],
        secrets: &[String],
        used: &[String],
    ) -> Result<bool> {
        for n in all {
            let parts = [
                (dead, "its dead link"),
                (secrets, "its secret"),
                (used, "its hosts in the running proxy"),
            ];
            let parts = parts.iter().filter(|(names, _)| names.contains(n));
            let parts: Vec<&str> = parts.map(|(_, what)| *what).collect();
            let shown = match definitions::is_name(n) {
                true => n.clone(),
                false => sys::quoted(n),
            };
            self.ui
                .line(Kind::Warn, &shown, "Remove", &parts.join(", "), "");
        }
        if !sys::stdin_is_tty() {
            return Err(fail_hint(
                "no terminal for the question; nothing was changed",
                format!("run '{} cred cleanup --force'", prog()),
            ));
        }
        self.ui.close_work();
        let agents = match used.is_empty() {
            true => Vec::new(),
            false => self.proxy_agents()?,
        };
        if !agents.is_empty() {
            let text = format!(
                "The running proxy is made new, which interrupts the agents of these projects for a short time: {}",
                agents.join(", ")
            );
            errln(&wrap(&text, self.ui.columns(), 0, false));
        }
        self.ui.confirm("Remove? [y/N] ")
    }

    /// The names of the files that the running proxy was made for
    fn files_of_proxy(&mut self) -> Result<Vec<String>> {
        if !sys::has("podman") || (!self.own_credentials() && !self.is_shared()) {
            return Ok(Vec::new());
        }
        let running = self.running_proxy()?;
        Ok(running.map_or_else(Vec::new, |f| files_in(&f.credentials)))
    }

    /// The proxy that runs for the enabled files of this place
    fn running_proxy(&mut self) -> Result<Option<Found>> {
        if self.own_credentials() {
            self.enter_project()?;
            self.project_name()?;
            self.check_container_folder()?;
        }
        let found = self.containers(&self.proxy_owner())?.remove(PROXY);
        Ok(found.filter(|f| f.running))
    }

    /// Makes the running proxy new when it uses one of the disabled files, and warns
    /// when it stays. `before`: the credentials with the files that were disabled
    fn close_at_once(&mut self, names: &[&str], before: &Credentials, yes: bool) -> Result<()> {
        if !sys::has("podman") {
            return Ok(());
        }
        let run = prog();
        if !self.own_credentials() && !self.is_shared() {
            self.ui.print_hint(&format!(
                "each project has its own proxy; run '{run} up' in those whose folder names these files"
            ));
            return Ok(());
        }
        let mut old = self.running_proxy();
        if matches!(old, Ok(None)) && !self.own_credentials() {
            // another command can be about to start it
            let _lock = self.lock_shared()?;
            old = self.running_proxy();
        }
        let in_use = |f: &Found| -> Vec<&str> {
            let used = names.iter().filter(|n| uses(&f.credentials, n));
            used.copied().collect()
        };
        let (used, result) = match old {
            Ok(old) => {
                let used = old.as_ref().map(in_use).unwrap_or_default();
                if used.is_empty() {
                    return Ok(());
                }
                let result = self.renew_without(&used, before, yes);
                (used, result)
            }
            Err(e) => (names.to_vec(), Err(e)),
        };
        // a failure can also come from the new proxy, which has not the login any more.
        // When nobody can tell, for example after Ctrl-C, the warning is right
        let stays = match &result {
            Ok(done) => !done,
            Err(_) => match self.running_proxy() {
                Ok(now) => now.is_some_and(|f| !in_use(&f).is_empty()),
                Err(_) => true,
            },
        };
        if stays {
            // disable refuses a name without a file, and cleanup finds it
            let place = self.credential_place();
            let (known, gone): (Vec<&str>, Vec<&str>) = used.iter().partition(|n| {
                definitions::has(&place.enabled, n)
                    || definitions::has(&definitions::available(), n)
            });
            let mut again = Vec::new();
            if !known.is_empty() {
                again.push(format!("'{run} cred disable --yes {}'", known.join(" ")));
            }
            if !gone.is_empty() {
                again.push(format!("'{run} cred cleanup --force'"));
            }
            let again = format!("run {}", again.join(" and "));
            self.ui.warn(
                format!("the running proxy still uses {}", used.join(", ")),
                match result {
                    Ok(_) => format!("{again} when an interruption is fine"),
                    Err(_) => format!("correct the error, then {again}"),
                },
            );
        }
        result.map(|_| ())
    }

    /// The projects whose agents run with the proxy of this place
    fn proxy_agents(&mut self) -> Result<Vec<String>> {
        Ok(match self.own_credentials() {
            false => self.shared_users()?.1,
            true if self.is_running(AGENT)? => vec![self.name.clone()],
            true => Vec::new(),
        })
    }

    /// The same, when the proxy runs and uses one of these files
    pub fn agents_of(&mut self, names: &[&str]) -> Result<Vec<String>> {
        let used = self.files_of_proxy()?;
        match names.iter().any(|n| used.iter().any(|u| u == n)) {
            true => self.proxy_agents(),
            false => Ok(Vec::new()),
        }
    }

    /// Returns false when the user wants no interruption now
    fn renew_without(&mut self, used: &[&str], before: &Credentials, yes: bool) -> Result<bool> {
        let projects = self.proxy_agents()?;
        if !yes && !projects.is_empty() {
            let why = format!("The running proxy still uses {}", used.join(", "));
            if !sys::stdin_is_tty() || !self.ask_interruption(&why, &projects)? {
                return Ok(false);
            }
        }
        // the answer can take long, so all is read after it, and under the lock
        let lock = match self.own_credentials() {
            true => {
                self.acquire_lock()?;
                None
            }
            false => Some(self.lock_shared()?),
        };
        let old = self.running_proxy()?;
        let Some(old) = old.filter(|f| used.iter().any(|n| uses(&f.credentials, n))) else {
            return Ok(true);
        };
        self.check_proxy_timeout()?;
        self.check_proxy_runtime()?;
        self.resolve_proxy_image()?;
        let mut c = self.check_credential_files()?;
        let held = match old.has_logins() {
            true => self.held_credentials(&self.proxy_owner())?,
            false => Held::default(),
        };
        // the others wait for up: the proxy has no secret for them
        let waiting = c.retain(|n| uses(&old.credentials, n));
        let id = self.isolation(PROXY)?.proxy_id();
        let credentials = c.keep(id, &held, before)?;
        let files = self.check_proxy_files()?;
        let files = self.open_hosts(files, &c);
        let files = files.not_wider(old.open);
        self.proxy_restart(&files, &c, Some(Kept { credentials, lock }))?;
        if !waiting.is_empty() {
            let text = format!("run '{} up' to apply {}", prog(), waiting.join(", "));
            self.ui.print_hint(&text);
        }
        Ok(true)
    }

    /// Sets the variables of the agent of this project again, and runs the scripts
    fn cred_provision(&mut self, only: Option<&str>) -> Result<()> {
        self.load_context()?;
        self.check_container_folder()?;
        let c = self.check_credentials()?;
        // a file without a login has nothing for the agent
        let place = self.credential_place();
        if let Some(n) = only.filter(|n| definitions::has(&place.enabled, n))
            && let File::Open(_) = self.any_definition(n, &place)?
        {
            return Err(fail_hint(
                format!("{n} only opens hosts and has no login"),
                "it changes nothing in the agent",
            ));
        }
        if let Some(n) = only.filter(|n| !c.enabled.iter().any(|d| d.name == *n)) {
            return Err(fail_hint(
                format!("the credential {n} is not enabled"),
                format!("run '{} cred enable {n}'", prog()),
            ));
        }
        if !self.is_running(AGENT)? {
            return Err(fail_hint(
                format!("container {} does not run", self.container(AGENT)),
                format!("run '{} up'", prog()),
            ));
        }
        let agent = self.container(AGENT);
        if !isolation_of(&agent)?.has_exec() && !container_has_sshd(&agent)? {
            return Err(fail_hint(
                format!(
                    "{agent} runs in a microVM, which has no exec, and its image has no sshd for the scripts"
                ),
                format!(
                    "'{} up' sets the variables of the enabled credentials",
                    prog()
                ),
            ));
        }
        self.provision_agent(&c, only)
    }
}

/// The text of the age file as a document that keeps comments and order
pub fn document(place: &Place, text: &str) -> Result<DocumentMut> {
    parse(&place.age_file, text)?;
    text.parse()
        .map_err(|_| fail(format!("{} holds no TOML", place.age_file)))
}

/// Writes a file that only the user can read, by a rename: a failure keeps the old
/// one. A link stays, and the file that it leads to is replaced
pub fn write_private(file: &str, data: &[u8]) -> Result<()> {
    let file = sys::real(file);
    let dir = sys::parent(&file);
    sys::mkdir(&dir)?;
    let what = || format!("cannot write {file}");
    let mut tmp = tempfile::Builder::new()
        .prefix(".credentials.")
        .permissions(std::fs::Permissions::from_mode(0o600))
        .tempfile_in(&dir)
        .or_fail(what())?;
    tmp.write_all(data).or_fail(what())?;
    tmp.as_file().sync_all().or_fail(what())?;
    tmp.persist(&file).map_err(|e| e.error).or_fail(what())?;
    Ok(())
}
