//! The commands of `cred`: which credential files are enabled, and their secrets in
//! the age file (AD-102). They change only files; up brings a change into the proxy

use std::io::Write;
use std::os::unix::fs::PermissionsExt;

use toml_edit::{DocumentMut, Item, Table, value};

use crate::age;
use crate::app::{App, prog};
use crate::cli::{CredCmd, CredListArgs};
use crate::container::AGENT;
use crate::credentials::{Place, Secrets, is_secret, lines, parse, reserved};
use crate::definitions::{self, Definition, File, USER_HINT};
use crate::error::{Error, IoContext, Result, fail, fail_hint, usage, usage_hint};
use crate::sys;
use crate::ui::Kind;

/// The error for a name that no file has. It is not quoted, as it can be the secret:
/// somebody forgot the name, and a token can look like one
fn unknown() -> Error {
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

impl App {
    pub fn cred(&mut self, cmd: &CredCmd) -> Result<()> {
        self.load_config()?;
        self.check_credential_keys()?;
        let place = self.credential_place();
        match cmd {
            CredCmd::List(a) => self.cred_list(a, &place),
            CredCmd::Set(a) => self.cred_set(known(&a.args, &place)?, &place),
            // also one without a file
            CredCmd::Unset(a) => self.cred_unset(one_name(&a.args)?, &place),
            CredCmd::Enable(a) => self.cred_enable(known(&a.args, &place)?, &place),
            CredCmd::Disable(a) => self.cred_disable(known(&a.args, &place)?, &place),
            CredCmd::Provision(a) if a.args.is_empty() => self.cred_provision(None),
            CredCmd::Provision(a) => self.cred_provision(Some(known(&a.args, &place)?)),
        }
    }

    /// Whom enable and disable are for, when it is one project
    fn cred_scope(&self) -> &'static str {
        match self.own_credentials() {
            true => "for this project",
            false => "",
        }
    }

    /// The definition `name`: the enabled file, else the available one
    fn any_definition(&self, name: &str, place: &Place) -> Result<File> {
        let folder = match definitions::has(&place.enabled, name) {
            true => place.enabled.clone(),
            false => definitions::available(),
        };
        Ok(definitions::load(&self.root, &folder, name)?)
    }

    /// The text of the age file; empty when there is none
    fn age_text(&mut self, place: &Place) -> Result<String> {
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

    fn cred_set(&mut self, name: &str, place: &Place) -> Result<()> {
        let Some(d) = self.any_definition(name, place)?.login() else {
            return Err(fail_hint(
                format!("{name} only opens hosts and has no login"),
                format!("run '{0} cred enable {name}', then '{0} up'", prog()),
            ));
        };
        let old = self.age_text(place)?;
        let mut doc = document(place, &old)?;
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
        doc[name] = Item::Table(entry);
        let new = doc.to_string();
        // the same check as in up, before the old file is gone
        let file = &place.age_file;
        lines(std::slice::from_ref(&d), &parse(file, &new)?, file)?;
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
        let old = self.age_text(place)?;
        let mut doc = document(place, &old)?;
        let file = &place.age_file;
        if doc.remove(name).is_none() {
            let there = |folder: &str| definitions::has(folder, name);
            if !there(&place.enabled) && !there(&definitions::available()) {
                return Err(unknown());
            }
            let details = format!("no credential for {name}");
            self.ui.line(Kind::Skip, file, "Unchanged", &details, "");
            return Ok(());
        }
        if doc.is_empty() {
            std::fs::remove_file(sys::real(file)).or_fail(format!("cannot remove {file}"))?;
            self.ui.ok(file, "Removed", name);
        } else {
            self.seal(place, &doc.to_string(), name)?;
        }
        if definitions::has(&place.enabled, name) {
            let run = prog();
            self.ui
                .print_hint(&format!("run '{run} cred disable {name}', then '{run} up'"));
        }
        Ok(())
    }

    /// Encrypts the text and replaces the age file
    fn seal(&mut self, place: &Place, text: &str, name: &str) -> Result<()> {
        let sealed = age::encrypt(text, place.identity.as_deref())?;
        let word = match sys::resolves(&place.age_file) {
            true => "Updated",
            false => "Created",
        };
        write_private(&place.age_file, &sealed)?;
        self.ui.ok(&place.age_file, word, name);
        Ok(())
    }

    /// Puts a link into the folder of the enabled files, when the file fits to them
    fn cred_enable(&mut self, name: &str, place: &Place) -> Result<()> {
        let available = definitions::available();
        let file = self.any_definition(name, place)?;
        if !definitions::has(&place.enabled, name) {
            let mut all = vec![file.clone()];
            for n in definitions::names(&place.enabled) {
                all.push(definitions::load(&self.root, &place.enabled, &n)?);
            }
            let all: Vec<Definition> = all.into_iter().filter_map(File::login).collect();
            self.ui
                .problems(&definitions::conflicts(&all, &reserved()))?;
            sys::mkdir(&place.enabled)?;
            let link = format!("{}/{name}.toml", place.enabled);
            // short between neighbours, so that both folders can move together; one of
            // them can be a link to another place
            let near = |p: &str| sys::parent(&sys::real(p));
            let target = match near(&available) == near(&place.enabled) {
                true => format!("../{}/{name}.toml", sys::basename(&sys::real(&available))),
                false => format!("{available}/{name}.toml"),
            };
            std::os::unix::fs::symlink(&target, &link).or_fail(format!("cannot create {link}"))?;
        }
        // the file can come from somebody else, and the agent can send data there
        let opens = format!("opens {}", file.hosts().join(", "));
        let details = match self.cred_scope() {
            "" => opens,
            scope => format!("{scope}; {opens}"),
        };
        self.ui.ok(name, "Enabled", &details);
        let run = prog();
        self.ui.print_hint(&match file {
            File::Login(_) => format!(
                "run '{run} up' to apply it, after '{run} cred set {name}' if it has no secret yet"
            ),
            File::Open(_) => format!("run '{run} up' to apply it"),
        });
        Ok(())
    }

    fn cred_disable(&mut self, name: &str, place: &Place) -> Result<()> {
        let link = format!("{}/{name}.toml", place.enabled);
        if !definitions::has(&place.enabled, name) {
            self.ui
                .line(Kind::Skip, name, "Disabled", "it was not enabled", "");
            return Ok(());
        }
        if !sys::is_link(&link) {
            return Err(fail_hint(
                format!("{link} is a file, not a link"),
                format!("move it to {} yourself", definitions::available()),
            ));
        }
        std::fs::remove_file(&link).or_fail(format!("cannot remove {link}"))?;
        self.ui.ok(name, "Disabled", self.cred_scope());
        self.ui
            .print_hint(&format!("run '{} up' to apply it", prog()));
        Ok(())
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
        self.provision_agent(&c, only)
    }
}

/// The text of the age file as a document that keeps comments and order
fn document(place: &Place, text: &str) -> Result<DocumentMut> {
    parse(&place.age_file, text)?;
    text.parse()
        .map_err(|_| fail(format!("{} holds no TOML", place.age_file)))
}

/// Writes a file that only the user can read, by a rename: a failure keeps the old
/// one. A link stays, and the file that it leads to is replaced
fn write_private(file: &str, data: &[u8]) -> Result<()> {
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
