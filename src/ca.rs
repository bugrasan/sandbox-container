//! The CA of this host user (AD-98): the proxy decrypts HTTPS with it, and the
//! agent trusts it. One CA serves all proxies

use std::fs::{DirBuilder, File};
use std::io::ErrorKind;
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
use std::str::FromStr;
use std::time::Duration;

use p384::SecretKey;
use p384::ecdsa::{DerSignature, SigningKey};
use p384::elliptic_curve::Generate;
use p384::pkcs8::{DecodePrivateKey, EncodePrivateKey, LineEnding};
use x509_cert::builder::profile::BuilderProfile;
use x509_cert::builder::{self, Builder, CertificateBuilder};
use x509_cert::certificate::{Certificate, TbsCertificate};
use x509_cert::der::asn1::UtcTime;
use x509_cert::der::{DecodePem, EncodePem};
use x509_cert::ext::pkix::{BasicConstraints, KeyUsage, KeyUsages, SubjectKeyIdentifier};
use x509_cert::ext::{Extension, ToExtension};
use x509_cert::name::Name;
use x509_cert::serial_number::SerialNumber;
use x509_cert::spki::{SubjectPublicKeyInfo, SubjectPublicKeyInfoRef};
use x509_cert::time::{Time, Validity};

use crate::app::{App, prog};
use crate::cli::CaArgs;
use crate::container::Bind;
use crate::error::{IoContext, Result, fail, fail_hint};
use crate::shared;
use crate::sys;
use crate::ui::Kind;

/// How long a CA is valid
const DAYS: i64 = 100;
/// From this number of days left on, sbxctr asks for a new CA
const WARN_DAYS: i64 = 30;
const DAY: i64 = 86_400;

/// Key and certificate in one file for Squid (tls-cert=), so that they always
/// belong together
const KEY_FILE: &str = "ca-key.pem";
/// The certificate alone, for the agent
const CERT_FILE: &str = "ca.pem";

/// The mode of both files, also of the key: Squid runs as user 13, another user
/// on the host, and has to read it. No other user gets to the file, as only you
/// can enter its folder (DIR_MODE); the proxy gets the file by a mount, which
/// starts below the folder
const FILE_MODE: u32 = 0o644;
const DIR_MODE: u32 = 0o700;

/// Where the agent has the certificate: the list of public CAs of Debian and
/// others, so that it trusts only the proxy
const AGENT_FILE: &str = "/etc/ssl/certs/ca-certificates.crt";

/// The variables of the agent for programs that read another list: OpenSSL in
/// images with other paths, Git there, Node, and Python requests (AD-98)
pub const AGENT_ENV: [(&str, &str); 4] = [
    ("SSL_CERT_FILE", AGENT_FILE),
    ("GIT_SSL_CAINFO", AGENT_FILE),
    ("NODE_EXTRA_CA_CERTS", AGENT_FILE),
    ("REQUESTS_CA_BUNDLE", AGENT_FILE),
];

const CERT_BEGIN: &str = "-----BEGIN CERTIFICATE-----";

/// The certificate of a CA that signs hosts and no other CA
struct Root;

impl BuilderProfile for Root {
    fn get_issuer(&self, subject: &Name) -> Name {
        subject.clone()
    }

    /// The agent sees this name, so it names neither you nor the host
    fn get_subject(&self) -> Name {
        Name::from_str("CN=sbxctr CA").expect("valid name")
    }

    fn build_extensions(
        &self,
        key: SubjectPublicKeyInfoRef<'_>,
        _issuer: SubjectPublicKeyInfoRef<'_>,
        tbs: &TbsCertificate,
    ) -> builder::Result<Vec<Extension>> {
        let usage = KeyUsages::KeyCertSign | KeyUsages::CRLSign;
        let limits = BasicConstraints {
            ca: true,
            path_len_constraint: Some(0),
        };
        Ok(vec![
            limits.to_extension(tbs.subject(), &[])?,
            KeyUsage(usage).to_extension(tbs.subject(), &[])?,
            SubjectKeyIdentifier::try_from(key)?.to_extension(tbs.subject(), &[])?,
        ])
    }
}

/// A CA as in its files
struct Ca {
    key: String,
    cert: String,
    /// The Unix times of its start and end
    start: i64,
    end: i64,
}

impl Ca {
    /// Makes a new CA. P-384: the proxy signs with it faster than with RSA, and
    /// P-256 is no longer recommended for a CA (AD-98)
    fn new(now: i64) -> builder::Result<Ca> {
        let time = |t: i64| {
            let t = Duration::from_secs(t.max(0) as u64);
            UtcTime::from_unix_duration(t).map(Time::UtcTime)
        };
        // an hour earlier, for a virtual machine whose clock is behind
        let (start, end) = (now - 3600, now + DAYS * DAY);
        let validity = Validity::new(time(start)?, time(end)?);
        let key = SecretKey::generate();
        let signer = SigningKey::from(&key);
        // the first bit is 0, as the number must be positive
        let mut serial = <[u8; 16]>::generate();
        serial[0] = serial[0] & 0x7f | 0x40;
        let cert = CertificateBuilder::new(
            Root,
            SerialNumber::new(&serial)?,
            validity,
            SubjectPublicKeyInfo::from_key(signer.verifying_key())?,
        )?
        .build::<_, DerSignature>(&signer)?;
        Ok(Ca {
            key: key
                .to_pkcs8_pem(LineEnding::LF)
                .map_err(|_| x509_cert::spki::Error::KeyMalformed)?
                .to_string(),
            cert: cert.to_pem(LineEnding::LF)?,
            start,
            end,
        })
    }

    /// Reads the text of KEY_FILE; none when it is not a key with its certificate
    fn parse(text: &str) -> Option<Ca> {
        let (key, cert) = text.split_at(text.find(CERT_BEGIN)?);
        let public = SecretKey::from_pkcs8_pem(key).ok()?.public_key();
        let parsed = Certificate::from_pem(cert).ok()?;
        let tbs = parsed.tbs_certificate();
        if *tbs.subject_public_key_info() != SubjectPublicKeyInfo::from_key(&public).ok()? {
            return None;
        }
        let unix = |t: Time| t.to_unix_duration().as_secs() as i64;
        Some(Ca {
            key: key.into(),
            cert: cert.into(),
            start: unix(tbs.validity().not_before),
            end: unix(tbs.validity().not_after),
        })
    }

    /// The days left, where a day that has begun counts; 0 when it has expired
    fn days_left(&self) -> i64 {
        let secs = (self.end - sys::now()).max(0);
        (secs + DAY - 1) / DAY
    }

    /// Fails when no program accepts the CA today
    fn check_dates(&self) -> Result<()> {
        let problem = if self.days_left() == 0 {
            format!("the CA expired on {}", date(self.end))
        } else if self.start > sys::now() {
            // made while the clock of the host was ahead
            format!("the CA is not valid before {}", date(self.start))
        } else {
            return Ok(());
        };
        Err(fail_hint(problem, replace_hint()))
    }
}

/// The local date of a Unix time
fn date(secs: i64) -> String {
    let t = jiff::Timestamp::from_second(secs).unwrap_or_default();
    jiff::ZonedDateTime::new(t, jiff::tz::TimeZone::system())
        .strftime("%Y-%m-%d")
        .to_string()
}

/// The folder of the CA. No agent can mount it: up refuses mounts that contain
/// the folder of the user config, or are inside it (LY-05)
pub fn dir() -> String {
    format!("{}/ca", sys::parent(&crate::config::user_config_path()))
}

fn replace_hint() -> String {
    format!("run '{} config ca --replace'", prog())
}

fn bind(file: &str, target: &str) -> Bind {
    Bind {
        source: format!("{}/{file}", dir()),
        target: target.into(),
        mode: "ro".into(),
    }
}

/// The mount of the agent; it never gets the file with the key
pub fn agent_bind() -> Bind {
    bind(CERT_FILE, AGENT_FILE)
}

pub fn proxy_bind() -> Bind {
    bind(KEY_FILE, "/ca/ca-key.pem")
}

/// Gives `file` this text and FILE_MODE. A running container still shows the old
/// file after a rename, so an existing file is overwritten
fn put(file: &str, text: &str) -> Result<()> {
    let set_mode =
        || sys::chmod(file, FILE_MODE).or_fail(format!("cannot change the mode of {file}"));
    // first, as the file can be read-only
    if sys::exists(file) && mode(file)? != FILE_MODE {
        set_mode()?;
    }
    if !sys::read(file).is_ok_and(|old| old == text) {
        sys::write(file, text)?;
        // a new file has the mode of the umask
        set_mode()?;
    }
    Ok(())
}

/// Removes a file or a link; a missing one is fine
fn remove(file: &str) -> Result<()> {
    match std::fs::remove_file(file) {
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
        r => r.or_fail(format!("cannot remove {file}")),
    }
}

fn mode(path: &str) -> Result<u32> {
    let m = std::fs::metadata(path).or_fail(format!("cannot read {path}"))?;
    Ok(m.permissions().mode() & 0o777)
}

/// What `load` did with the files
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Files {
    Kept,
    /// The same files with a new CA, which running containers see
    Overwritten,
    /// New files: a running container still has the old ones until it starts again
    Made,
}

/// The CA in folder `dir`: a new one when there is none, or with `replace`
fn load(dir: &str, replace: bool) -> Result<(Ca, Files)> {
    // up knows only the folder of the user config, not where a link leads (LY-05)
    if sys::is_link(dir) {
        return Err(fail_hint(
            format!("{dir} is a symlink"),
            "remove it; the folder of the CA must be there itself",
        ));
    }
    if !sys::exists(dir) {
        sys::mkdir(&sys::parent(dir))?;
        match DirBuilder::new().mode(DIR_MODE).create(dir) {
            // another command was faster
            Err(e) if e.kind() == ErrorKind::AlreadyExists => {}
            r => r.or_fail(format!("cannot create {dir}"))?,
        }
    }
    // one command at a time; the lock ends with `lock`
    let lock = File::open(dir).or_fail(format!("cannot open {dir}"))?;
    lock.lock().or_fail(format!("cannot lock {dir}"))?;

    let (key_file, cert_file) = (format!("{dir}/{KEY_FILE}"), format!("{dir}/{CERT_FILE}"));
    let files = [&key_file, &cert_file];
    let old_mode = mode(dir)?;
    let open = old_mode & 0o077 != 0;
    if replace {
        sys::chmod(dir, DIR_MODE).or_fail(format!("cannot change the mode of {dir}"))?;
        // others can still have the old files open; a link leads out of the folder
        for f in files.into_iter().filter(|f| open || sys::is_link(f)) {
            if let Err(e) = remove(f) {
                // the mode is the only sign that others could know the key
                let _ = sys::chmod(dir, old_mode);
                return Err(e);
            }
        }
    } else if open {
        return Err(fail_hint(
            format!("other users can open {dir}, so they can know the key of the CA"),
            replace_hint(),
        ));
    } else if let Some(f) = files.into_iter().find(|f| sys::is_link(f)) {
        return Err(fail_hint(format!("{f} is a symlink"), replace_hint()));
    }
    let done = match sys::exists(&key_file) {
        false => Files::Made,
        true if replace => Files::Overwritten,
        true => Files::Kept,
    };
    let ca = if done == Files::Kept {
        Ca::parse(&sys::read(&key_file)?)
            .ok_or_else(|| fail_hint(format!("{key_file} is damaged"), replace_hint()))?
    } else {
        Ca::new(sys::now()).map_err(|e| fail(format!("cannot make a CA: {e}")))?
    };
    put(&key_file, &format!("{}{}", ca.key, ca.cert))?;
    put(&cert_file, &ca.cert)?;
    Ok((ca, done))
}

/// The text for a number of days left
fn days_text(days: i64) -> String {
    format!("{days} {}", if days == 1 { "day" } else { "days" })
}

impl App {
    /// The status line of the CA; from WARN_DAYS on, a warning
    fn show_ca(&mut self, ca: &Ca, word: &str) {
        let days = ca.days_left();
        let details = format!("until {}, {} left", date(ca.end), days_text(days));
        let (kind, hint) = match days <= WARN_DAYS {
            true => (Kind::Warn, replace_hint()),
            false => (Kind::Ok, String::new()),
        };
        let file = format!("{}/{CERT_FILE}", dir());
        self.ui.line(kind, &file, word, &details, &hint);
    }

    /// CF-78: makes a new CA, and restarts the proxies, as Squid reads the key
    /// only at its start
    fn replace_ca(&mut self) -> Result<()> {
        let (ca, files) = load(&dir(), true)?;
        self.show_ca(&ca, "Updated");
        self.restart_proxies(&match files {
            // the agents still have the files of the old CA
            Files::Made => format!(
                "run '{0} stop' and '{0} start' in each project that runs",
                prog()
            ),
            _ => "programs that already run in an agent, such as claude, must start again".into(),
        })
    }

    /// CF-76: makes a missing CA and shows it; with --replace, makes a new one
    pub fn config_ca(&mut self, a: &CaArgs) -> Result<()> {
        self.load_config()?;
        if a.replace {
            return self.replace_ca();
        }
        let (ca, files) = load(&dir(), false)?;
        ca.check_dates()?;
        self.show_ca(
            &ca,
            match files {
                Files::Kept => "OK",
                _ => "Created",
            },
        );
        Ok(())
    }

    /// CF-80: the CA for up and start: makes a missing one, and asks for a new one
    /// in time. The containers of this project must start after it
    pub fn ready_ca(&mut self) -> Result<()> {
        let (ca, files) = load(&dir(), false)?;
        if files == Files::Made {
            self.show_ca(&ca, "Created");
            // they still have the files of a CA that somebody removed
            self.containers_stop(None)?;
            if self.shared_proxy()?.is_some_and(|s| s.found.running) {
                self.restart_proxy(&shared::name())?;
                self.ui.warn(
                    "the agents of other projects still trust the CA that was removed",
                    format!(
                        "run '{0} stop' and '{0} start' in each project that runs",
                        prog()
                    ),
                );
            }
            return Ok(());
        }
        ca.check_dates()?;
        if ca.days_left() > WARN_DAYS {
            return Ok(());
        }
        let left = days_text(ca.days_left());
        if !sys::stdin_is_tty() {
            self.ui
                .warn(format!("the CA expires in {left}"), replace_hint());
            return Ok(());
        }
        let question = format!("The CA expires in {left}. Replace it now? [y/N] ");
        if self.ui.confirm(&question)? {
            self.replace_ca()?;
        }
        Ok(())
    }

    /// CF-81: a warning before exec; other problems are for up and start
    pub fn warn_ca(&mut self) {
        let text = sys::read(&format!("{}/{KEY_FILE}", dir())).unwrap_or_default();
        let problem = match Ca::parse(&text).map(|ca| ca.days_left()) {
            Some(0) => "the CA has expired, so HTTPS fails in the agent".into(),
            Some(days) if days <= WARN_DAYS => format!("the CA expires in {}", days_text(days)),
            _ => return,
        };
        self.ui.warn(problem, replace_hint());
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::os::unix::fs::MetadataExt;

    use super::*;

    const KEY: &str = "PRIVATE KEY";

    fn folder() -> (tempfile::TempDir, String) {
        let d = tempfile::tempdir().unwrap();
        // also the parent of the folder is missing
        let ca = format!("{}/sbxctr/ca", d.path().to_str().unwrap());
        (d, ca)
    }

    fn text(dir: &str, name: &str) -> String {
        fs::read_to_string(format!("{dir}/{name}")).unwrap()
    }

    #[test]
    fn a_new_ca_is_read_back() {
        let ca = Ca::new(1_800_000_000).unwrap();
        let read = Ca::parse(&format!("{}{}", ca.key, ca.cert)).unwrap();
        assert_eq!(read.start, 1_800_000_000 - 3600);
        assert_eq!(read.end, 1_800_000_000 + 100 * 86_400);
        assert_eq!((read.key, read.cert), (ca.key, ca.cert.clone()));

        let cert = Certificate::from_pem(&ca.cert).unwrap();
        let tbs = cert.tbs_certificate();
        assert_eq!(tbs.subject().to_string(), "CN=sbxctr CA");
        assert_eq!(tbs.issuer(), tbs.subject());
        let (critical, limits) = tbs.get_extension::<BasicConstraints>().unwrap().unwrap();
        assert!(critical && limits.ca && limits.path_len_constraint == Some(0));
        let (critical, usage) = tbs.get_extension::<KeyUsage>().unwrap().unwrap();
        assert!(critical && usage.key_cert_sign() && usage.crl_sign());
        assert!(
            tbs.get_extension::<SubjectKeyIdentifier>()
                .unwrap()
                .is_some()
        );
        // two CAs have the same name, so their numbers must differ
        let other = Certificate::from_pem(Ca::new(1_800_000_000).unwrap().cert).unwrap();
        assert_ne!(other.tbs_certificate().serial_number(), tbs.serial_number());
    }

    #[test]
    fn a_damaged_file_is_no_ca() {
        let (a, b) = (Ca::new(0).unwrap(), Ca::new(0).unwrap());
        for bad in [
            String::new(),
            a.key.clone(),
            a.cert.clone(),
            format!("{}{}", a.key, b.cert),
            format!("{}{}", a.key, &a.cert[..200]),
        ] {
            assert!(Ca::parse(&bad).is_none(), "{bad}");
        }
    }

    #[test]
    fn only_you_enter_the_folder_and_only_the_proxy_file_has_the_key() {
        let (_d, dir) = folder();
        assert_eq!(load(&dir, false).unwrap().1, Files::Made);
        assert_eq!(mode(&dir).unwrap(), 0o700);
        for f in [KEY_FILE, CERT_FILE] {
            assert_eq!(mode(&format!("{dir}/{f}")).unwrap(), 0o644);
        }
        assert!(text(&dir, KEY_FILE).contains(KEY));
        assert!(!text(&dir, CERT_FILE).contains(KEY));
        assert!(text(&dir, KEY_FILE).ends_with(&text(&dir, CERT_FILE)));
    }

    #[test]
    fn a_ca_stays_until_it_is_replaced_in_the_same_files() {
        let (_d, dir) = folder();
        load(&dir, false).unwrap();
        let state = |f: &str| {
            let inode = fs::metadata(format!("{dir}/{f}")).unwrap().ino();
            (inode, text(&dir, f))
        };
        let (key, cert) = (state(KEY_FILE), state(CERT_FILE));
        // a lost or changed certificate comes back from the file with the key
        fs::write(format!("{dir}/{CERT_FILE}"), "").unwrap();
        assert_eq!(load(&dir, false).unwrap().1, Files::Kept);
        assert_eq!(
            (state(KEY_FILE), state(CERT_FILE)),
            (key.clone(), cert.clone())
        );

        assert_eq!(load(&dir, true).unwrap().1, Files::Overwritten);
        assert_eq!(state(KEY_FILE).0, key.0);
        assert_eq!(state(CERT_FILE).0, cert.0);
        assert_ne!(state(CERT_FILE).1, cert.1);
    }

    #[test]
    fn an_open_folder_and_a_damaged_file_need_a_new_ca() {
        let (_d, dir) = folder();
        load(&dir, false).unwrap();
        let key_file = format!("{dir}/{KEY_FILE}");
        let old = File::open(&key_file).unwrap();
        sys::chmod(&dir, 0o750).unwrap();
        let e = load(&dir, false).err().unwrap().to_string();
        assert!(e.starts_with("other users can open "), "{e}");
        assert_eq!(load(&dir, true).unwrap().1, Files::Made);
        assert_eq!(mode(&dir).unwrap(), 0o700);
        // who has the old file open does not get the new key
        let seen = std::io::read_to_string(old).unwrap();
        assert_ne!(seen, text(&dir, KEY_FILE));

        // a link that another user put there is not followed
        let elsewhere = format!("{dir}/../elsewhere");
        fs::write(&elsewhere, "").unwrap();
        fs::remove_file(&key_file).unwrap();
        std::os::unix::fs::symlink(&elsewhere, &key_file).unwrap();
        sys::chmod(&dir, 0o777).unwrap();
        load(&dir, true).unwrap();
        assert_eq!(fs::read_to_string(&elsewhere).unwrap(), "");

        fs::write(&key_file, "x").unwrap();
        let e = load(&dir, false).err().unwrap().to_string();
        assert!(e.ends_with("ca-key.pem is damaged"), "{e}");
        load(&dir, true).unwrap();
        load(&dir, false).unwrap();
    }

    #[test]
    fn a_read_only_file_is_no_obstacle() {
        let (_d, dir) = folder();
        load(&dir, false).unwrap();
        for (file_mode, replace) in [(0o400, false), (0o400, true), (0o000, true)] {
            for f in [KEY_FILE, CERT_FILE] {
                sys::chmod(format!("{dir}/{f}"), file_mode).unwrap();
            }
            load(&dir, replace).unwrap();
            assert_eq!(mode(&format!("{dir}/{KEY_FILE}")).unwrap(), 0o644);
        }
    }

    #[test]
    fn the_folder_is_no_link() {
        let (_d, dir) = folder();
        load(&dir, false).unwrap();
        fs::rename(&dir, format!("{dir}.real")).unwrap();
        std::os::unix::fs::symlink(format!("{dir}.real"), &dir).unwrap();
        for replace in [false, true] {
            let e = load(&dir, replace).err().unwrap().to_string();
            assert!(e.ends_with("/ca is a symlink"), "{e}");
        }
    }

    #[test]
    fn no_file_is_a_link() {
        let (_d, dir) = folder();
        load(&dir, false).unwrap();
        for f in [KEY_FILE, CERT_FILE] {
            let (file, elsewhere) = (format!("{dir}/{f}"), format!("{dir}/../{f}"));
            fs::rename(&file, &elsewhere).unwrap();
            let old = fs::read_to_string(&elsewhere).unwrap();
            std::os::unix::fs::symlink(&elsewhere, &file).unwrap();
            let e = load(&dir, false).err().unwrap().to_string();
            assert!(e.ends_with(&format!("{f} is a symlink")), "{e}");
            load(&dir, true).unwrap();
            assert!(!sys::is_link(&file));
            assert_eq!(fs::read_to_string(&elsewhere).unwrap(), old);
        }
    }

    #[test]
    fn a_failed_replace_keeps_the_sign_of_an_open_folder() {
        let (_d, dir) = folder();
        // a folder in place of the file cannot be removed as a file
        fs::create_dir_all(format!("{dir}/{KEY_FILE}")).unwrap();
        sys::chmod(&dir, 0o755).unwrap();
        let e = load(&dir, true).err().unwrap().to_string();
        assert!(e.contains("cannot remove "), "{e}");
        assert_eq!(mode(&dir).unwrap(), 0o755);
    }

    #[test]
    fn replace_repairs_a_folder_that_you_cannot_enter() {
        let (_d, dir) = folder();
        load(&dir, false).unwrap();
        sys::chmod(&dir, 0o600).unwrap();
        load(&dir, true).unwrap();
        assert_eq!(mode(&dir).unwrap(), 0o700);
    }

    #[test]
    fn commands_at_the_same_time_make_one_ca() {
        let (_d, dir) = folder();
        let new = std::thread::scope(|s| {
            let all: Vec<_> = (0..8).map(|_| s.spawn(|| load(&dir, false))).collect();
            all.into_iter()
                .map(|t| t.join().unwrap().unwrap().1)
                .filter(|done| *done == Files::Made)
                .count()
        });
        assert_eq!(new, 1);
        assert!(text(&dir, KEY_FILE).ends_with(&text(&dir, CERT_FILE)));
    }
}
