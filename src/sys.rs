//! The host: processes, signals, clock, paths, and files

use std::fs;
use std::io::{self, IsTerminal, Read, Write};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::os::unix::process::ExitStatusExt;
use std::path::{Component, Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver};
use std::sync::{Arc, LazyLock, OnceLock};
use std::time::{Duration, Instant};

use regex::Regex;
use sha2::{Digest, Sha256};

use crate::error::{Error, IoContext, Result};

/// A regex that is compiled once
macro_rules! re {
    ($re:expr) => {{
        static RE: std::sync::LazyLock<regex::Regex> =
            std::sync::LazyLock::new(|| regex::Regex::new($re).expect("valid regex"));
        &*RE
    }};
}
pub(crate) use re;

// --- facts of the build and the host ---

/// The version: 10.0.0 for a release, else a tagged build such as 10.0.0-dev
pub static VERSION: LazyLock<String> = LazyLock::new(|| {
    if cfg!(feature = "test-hooks")
        && let Some(v) = env("SBXCTR_TEST_VERSION")
    {
        return v;
    }
    env!("CARGO_PKG_VERSION").into()
});

/// The parts of a release version, in their order; none for a tagged build. The
/// whole number of a release until 8 counts as <n>.0.0
pub fn release_number(version: &str) -> Option<[u64; 3]> {
    let parts = re!(r"^([0-9]+)(?:\.([0-9]+)\.([0-9]+))?$").captures(version)?;
    let part = |i| parts.get(i).map_or(Some(0), |p| p.as_str().parse().ok());
    Some([part(1)?, part(2)?, part(3)?])
}

/// The Git tag of release `version` (AD-94); only the bats suite still runs as
/// a version until 8, whose tag has a v
pub fn release_tag(version: &str) -> String {
    let v = if version.contains('.') { "" } else { "v" };
    format!("{v}{version}")
}

static OS: LazyLock<String> = LazyLock::new(|| {
    if cfg!(feature = "test-hooks") {
        return capture(Command::new("uname"))
            .map(|o| o.out.trim().to_string())
            .unwrap_or_default();
    }
    match std::env::consts::OS {
        "macos" => "Darwin",
        "linux" => "Linux",
        _ => "unknown",
    }
    .to_string()
});

pub fn is_linux() -> bool {
    *OS == "Linux"
}

pub fn is_mac() -> bool {
    *OS == "Darwin"
}

/// The value of environment variable `name`; an empty one counts as unset
pub fn env(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|v| !v.is_empty())
}

pub fn home() -> String {
    env("HOME").unwrap_or_default()
}

/// MAC-02: PATH with the Homebrew GNU tools first, which acceptance.sh of the
/// base needs on macOS; none on Linux. Untested on macOS (MAC-06)
pub fn gnu_path() -> Option<String> {
    if !is_mac() {
        return None;
    }
    let mut cmd = Command::new("brew");
    cmd.arg("--prefix");
    let prefix = capture(cmd)
        .ok()
        .filter(|o| o.code == 0)
        .map(|o| o.out.trim().to_string());
    let prefixes = match prefix {
        Some(p) if !p.is_empty() => vec![p],
        _ => vec!["/opt/homebrew".into(), "/usr/local".into()],
    };
    let mut path = std::env::var("PATH").unwrap_or_default();
    for p in prefixes {
        for tool in ["coreutils", "findutils", "gnu-sed"] {
            let dir = format!("{p}/opt/{tool}/libexec/gnubin");
            if is_dir(&dir) {
                path = format!("{dir}:{path}");
            }
        }
    }
    Some(path)
}

// --- clock (the bats suite stubs sleep and date with a fake clock) ---

fn date(args: &[&str]) -> String {
    let mut cmd = Command::new("date");
    cmd.args(args);
    capture(cmd)
        .map(|o| o.out.trim().to_string())
        .unwrap_or_default()
}

pub fn now() -> i64 {
    if cfg!(feature = "test-hooks") {
        return date(&["+%s"]).parse().unwrap_or_default();
    }
    jiff::Timestamp::now().as_second()
}

/// Sleeps `secs` seconds; a signal ends it
pub fn sleep(secs: u64) -> Result<()> {
    if cfg!(feature = "test-hooks") {
        let mut cmd = Command::new("sleep");
        cmd.arg(secs.to_string());
        run(cmd)?;
        return Ok(());
    }
    for _ in 0..secs * 20 {
        std::thread::sleep(Duration::from_millis(50));
        interrupted()?;
    }
    Ok(())
}

/// The UTC time of a backup name, such as 20260101T000000Z
pub fn utc_stamp() -> String {
    let form = "%Y%m%dT%H%M%SZ";
    if cfg!(feature = "test-hooks") {
        return date(&["-u", &format!("+{form}")]);
    }
    jiff::Timestamp::now().strftime(form).to_string()
}

/// The local time of a folder of keep, such as 20260101-000000
pub fn local_stamp() -> String {
    let form = "%Y%m%d-%H%M%S";
    if cfg!(feature = "test-hooks") {
        return date(&[&format!("+{form}")]);
    }
    jiff::ZonedDateTime::now().strftime(form).to_string()
}

// --- signals ---

/// The signals that the cleanup outlives, each with whether it arrived. INT is
/// first: of two that arrive together, it decides, as in a shell
static SIGNALS: LazyLock<[(i32, Arc<AtomicBool>); 3]> = LazyLock::new(|| {
    use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};
    [SIGINT, SIGTERM, SIGHUP].map(|sig| (sig, Arc::default()))
});

/// The first signal; later ones do not change the exit status
static FIRST_SIGNAL: OnceLock<i32> = OnceLock::new();

/// Whether the caller ignores signal `sig`, as nohup does. Only Linux tells it
/// without unsafe code (TD-25)
fn is_ignored(sig: i32) -> bool {
    fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| {
            let mask = s.lines().find_map(|l| l.strip_prefix("SigIgn:"))?;
            u64::from_str_radix(mask.trim(), 16).ok()
        })
        .is_some_and(|mask| mask >> (sig - 1) & 1 == 1)
}

/// From here on, INT, TERM, and HUP (a closed terminal) do not kill the process:
/// every wait of this module returns the error of `interrupted`, so that the
/// cleanup runs. As in a shell, a signal that is ignored at the start stays so
pub fn catch_signals() {
    for (sig, arrived) in SIGNALS.iter().filter(|(sig, _)| !is_ignored(*sig)) {
        // a failed registration leaves the default action: the signal kills
        let _ = signal_hook::flag::register(*sig, arrived.clone());
    }
}

/// Fails with exit status 130, 143, or 129 after INT, TERM, or HUP
pub fn interrupted() -> Result<()> {
    let sig = FIRST_SIGNAL.get().copied().or_else(|| {
        let (sig, _) = SIGNALS
            .iter()
            .find(|(_, arrived)| arrived.load(Ordering::SeqCst))?;
        Some(*FIRST_SIGNAL.get_or_init(|| *sig))
    });
    sig.map_or(Ok(()), |sig| Err(Error::Exit(128 + sig)))
}

// --- processes ---

pub struct Output {
    pub code: i32,
    pub out: String,
    pub err: String,
}

/// The exit status as a shell reports it
fn code(status: ExitStatus) -> i32 {
    status
        .code()
        .unwrap_or_else(|| 128 + status.signal().unwrap_or(0))
}

fn not_started(cmd: &Command, e: &io::Error) -> (i32, String) {
    let name = cmd.get_program().to_string_lossy();
    if e.kind() == io::ErrorKind::NotFound {
        (127, format!("{name}: command not found"))
    } else {
        (126, format!("{name}: {}", crate::error::reason(e)))
    }
}

/// Runs a command with its output on the terminal and returns its exit status
pub fn run(mut cmd: Command) -> Result<i32> {
    let _ = io::stdout().flush();
    let code = match cmd.status() {
        Ok(s) => code(s),
        Err(e) => {
            let (code, text) = not_started(&cmd, &e);
            crate::ui::errln(&text);
            code
        }
    };
    // as a shell does, the signal counts once the command has ended
    interrupted()?;
    Ok(code)
}

/// Runs a command; a failure ends this one with the same exit status
pub fn must(cmd: Command) -> Result<()> {
    match run(cmd)? {
        0 => Ok(()),
        code => Err(Error::Exit(code)),
    }
}

/// Runs a command and captures stdout and stderr; it gets no input
pub fn capture(cmd: Command) -> Result<Output> {
    output(cmd, None)
}

/// The same for a command that reads `input` from a pipe
pub fn feed(cmd: Command, input: Vec<u8>) -> Result<Output> {
    output(cmd, Some(input))
}

/// The same for a command whose output and end the agent decides about: it ends after
/// `limit`, and no more than `max` bytes of each output are kept. None: it took too
/// long
pub fn feed_limited(
    mut cmd: Command,
    input: Vec<u8>,
    limit: Duration,
    max: u64,
) -> Result<Option<Output>> {
    let _ = io::stdout().flush();
    let child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn();
    let mut child = match child {
        Ok(c) => c,
        Err(e) => {
            let (code, err) = not_started(&cmd, &e);
            let out = String::new();
            return Ok(Some(Output { code, out, err }));
        }
    };
    // nothing here waits for these threads without a limit, as a process that the
    // command left behind can keep the pipes open
    if let Some(mut pipe) = child.stdin.take() {
        std::thread::spawn(move || pipe.write_all(&input));
    }
    let (out, err) = (
        keep(child.stdout.take(), max),
        keep(child.stderr.take(), max),
    );
    let start = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            Ok(None) if start.elapsed() < limit && interrupted().is_ok() => {
                std::thread::sleep(Duration::from_millis(20));
            }
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                break None;
            }
        }
    };
    interrupted()?;
    let text = |r: Receiver<Vec<u8>>| {
        let bytes = r.recv_timeout(Duration::from_secs(1)).unwrap_or_default();
        String::from_utf8_lossy(&bytes).into_owned()
    };
    Ok(status.map(|s| Output {
        code: code(s),
        out: text(out),
        err: text(err),
    }))
}

/// Reads a pipe to its end and sends the last `max` bytes, or a few more
fn keep(pipe: Option<impl Read + Send + 'static>, max: u64) -> Receiver<Vec<u8>> {
    let (send, receive) = mpsc::channel();
    std::thread::spawn(move || {
        let (mut all, mut buf) = (Vec::new(), [0u8; 4096]);
        if let Some(mut pipe) = pipe {
            while let Ok(n @ 1..) = pipe.read(&mut buf) {
                all.extend_from_slice(&buf[..n]);
                let more = all.len().saturating_sub(max as usize);
                all.drain(..more);
            }
        }
        send.send(all)
    });
    receive
}

fn output(mut cmd: Command, input: Option<Vec<u8>>) -> Result<Output> {
    let _ = io::stdout().flush();
    let child = cmd
        .stdin(match input {
            Some(_) => Stdio::piped(),
            None => Stdio::null(),
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn();
    let child = child.map(|mut c| {
        // on its own, as the command can write before it has read everything; one
        // that ends early closes the pipe
        if let (Some(mut pipe), Some(input)) = (c.stdin.take(), input) {
            std::thread::spawn(move || pipe.write_all(&input));
        }
        c
    });
    let res = match child.and_then(Child::wait_with_output) {
        Ok(o) => Output {
            code: code(o.status),
            out: String::from_utf8_lossy(&o.stdout).into_owned(),
            err: String::from_utf8_lossy(&o.stderr).into_owned(),
        },
        Err(e) => {
            let (code, err) = not_started(&cmd, &e);
            Output {
                code,
                out: String::new(),
                err,
            }
        }
    };
    interrupted()?;
    Ok(res)
}

/// Succeeds when command `name` is on PATH
pub fn has(name: &str) -> bool {
    which::which(name).is_ok()
}

/// A folder that stands for / before /proc and /sys, in the tests only
pub fn test_root() -> String {
    match cfg!(feature = "test-hooks") {
        true => env("SBXCTR_ROOT").unwrap_or_default(),
        false => String::new(),
    }
}

/// The first version number in the first 3 lines of `<name> --version`
/// (shellcheck prints it on line 2); empty when there is none
pub fn tool_version(name: &str) -> String {
    let mut cmd = Command::new(name);
    cmd.arg("--version");
    let out = capture(cmd).map(|o| o.out).unwrap_or_default();
    out.lines()
        .take(3)
        .find_map(|l| first_match(re!(r"[0-9]+(\.[0-9]+)*"), l))
        .unwrap_or_default()
}

pub fn first_match(re: &Regex, s: &str) -> Option<String> {
    re.find(s).map(|m| m.as_str().to_string())
}

/// True when version `a` is `b` or later, compared number by number
pub fn version_ge(a: &str, b: &str) -> bool {
    let nums = |s: &str| {
        s.split('.')
            .map(|n| n.parse().unwrap_or(0))
            .collect::<Vec<u64>>()
    };
    let (mut a, mut b) = (nums(a), nums(b));
    let n = a.len().max(b.len());
    a.resize(n, 0);
    b.resize(n, 0);
    a >= b
}

// --- input ---

/// The number in `v`, when it is a whole number from `min` to `max`
pub fn in_range(v: &str, min: u64, max: u64) -> Option<u64> {
    if !re!("^[0-9]+$").is_match(v) {
        return None;
    }
    v.parse().ok().filter(|n| (min..=max).contains(n))
}

/// Reads one line of stdin without its newline, byte by byte, so nothing is
/// taken from a later reader; a signal ends the wait
pub fn read_line() -> Result<String> {
    use rustix::event::{PollFd, PollFlags, Timespec, poll};
    let stdin = rustix::stdio::stdin();
    let mut line = Vec::new();
    loop {
        let mut fds = [PollFd::new(&stdin, PollFlags::IN)];
        let tick = Timespec {
            tv_sec: 0,
            tv_nsec: 100_000_000,
        };
        let ready = poll(&mut fds, Some(&tick));
        interrupted()?;
        if matches!(ready, Ok(0) | Err(rustix::io::Errno::INTR)) {
            continue;
        }
        let mut byte = [0u8];
        match rustix::io::read(stdin, &mut byte) {
            Ok(1) if byte[0] != b'\n' => line.push(byte[0]),
            Err(rustix::io::Errno::INTR) => {}
            _ => break,
        }
    }
    Ok(String::from_utf8_lossy(&line)
        .trim_matches([' ', '\t'])
        .to_string())
}

/// Whether more input comes to stdin in the next moment, as from a paste
pub fn stdin_has_input() -> bool {
    use rustix::event::{PollFd, PollFlags, Timespec, poll};
    let stdin = rustix::stdio::stdin();
    let now = Timespec {
        tv_sec: 0,
        tv_nsec: 100_000_000,
    };
    poll(&mut [PollFd::new(&stdin, PollFlags::IN)], Some(&now)).is_ok_and(|n| n > 0)
}

pub fn stdin_is_tty() -> bool {
    io::stdin().is_terminal()
}

// --- paths ---

/// A builder of temp folders that only the user can enter, as mktemp -d makes
pub fn temp_dir(prefix: &str) -> tempfile::Builder<'_, 'static> {
    let mut b = tempfile::Builder::new();
    b.prefix(prefix)
        .permissions(fs::Permissions::from_mode(0o700));
    b
}

pub fn is_file(p: impl AsRef<Path>) -> bool {
    p.as_ref().is_file()
}

pub fn is_dir(p: impl AsRef<Path>) -> bool {
    p.as_ref().is_dir()
}

pub fn is_link(p: impl AsRef<Path>) -> bool {
    p.as_ref().is_symlink()
}

/// True for anything at the path, also a broken symlink
pub fn exists(p: impl AsRef<Path>) -> bool {
    fs::symlink_metadata(p).is_ok()
}

/// `base`, or with -1, -2, and so on behind it when that exists
pub fn free_path(base: String) -> String {
    let mut path = base.clone();
    let mut n = 1;
    while exists(&path) {
        path = format!("{base}-{n}");
        n += 1;
    }
    path
}

/// True when the path leads to something; false for a broken symlink
pub fn resolves(p: impl AsRef<Path>) -> bool {
    p.as_ref().exists()
}

/// True when one of the paths is inside the other, or both are the same
pub fn overlaps(a: &str, b: &str) -> bool {
    within(a, b) || within(b, a)
}

/// True when both paths are the same folder or file
pub fn same_file(a: impl AsRef<Path>, b: impl AsRef<Path>) -> bool {
    match (fs::metadata(a), fs::metadata(b)) {
        (Ok(a), Ok(b)) => a.dev() == b.dev() && a.ino() == b.ino(),
        _ => false,
    }
}

/// The folder where the command was called; main reads it before any change
pub static START_DIR: LazyLock<String> = LazyLock::new(cwd);

/// The current folder without symlinks
pub fn cwd() -> String {
    let d = std::env::current_dir()
        .and_then(fs::canonicalize)
        .unwrap_or_default();
    d.to_string_lossy().into_owned()
}

/// Makes `p` absolute and drops `.`, `..`, and double slashes, by its text only
pub fn normalize(p: &str) -> String {
    let mut out = PathBuf::from("/");
    for c in Path::new(&cwd()).join(p).components() {
        match c {
            Component::ParentDir => {
                out.pop();
            }
            Component::Normal(n) => out.push(n),
            _ => {}
        }
    }
    out.to_string_lossy().into_owned()
}

/// The path without symlinks, `.`, and `..`; its last parts may be missing
pub fn real(p: &str) -> String {
    let p = real_limited(&Path::new(&cwd()).join(p), 40);
    p.to_string_lossy().into_owned()
}

/// Keeps the bytes of link targets, so that no link leads elsewhere than for the
/// kernel
fn real_limited(full: &Path, links: u32) -> PathBuf {
    let mut out = PathBuf::from("/");
    let mut parts = full.components();
    while let Some(c) = parts.next() {
        match c {
            Component::ParentDir => {
                out.pop();
            }
            Component::Normal(n) => {
                let next = out.join(n);
                match fs::read_link(&next) {
                    Ok(target) if links > 0 => {
                        let rest = out.join(target).join(parts.as_path());
                        return real_limited(&rest, links - 1);
                    }
                    _ => out = next,
                }
            }
            _ => {}
        }
    }
    out
}

/// True when path `p` is folder `dir` or below it, by their text
pub fn within(p: &str, dir: &str) -> bool {
    Path::new(p).starts_with(dir)
}

/// PA-01: one slash for several, and none at the end (/ stays /); only the
/// text changes, so symlinks and .. stay
pub fn clean_slashes(p: &str) -> String {
    let s = re!("/+").replace_all(p, "/").into_owned();
    if s == "/" {
        s
    } else {
        s.strip_suffix('/').map(str::to_string).unwrap_or(s)
    }
}

/// A leading ~ as $HOME
pub fn expand_home(p: &str) -> String {
    match p.strip_prefix('~') {
        Some(rest) if rest.is_empty() || rest.starts_with('/') => format!("{}{rest}", home()),
        _ => p.to_string(),
    }
}

pub fn parent(p: &str) -> String {
    Path::new(p)
        .parent()
        .unwrap_or(Path::new("/"))
        .to_string_lossy()
        .into_owned()
}

pub fn basename(p: &str) -> &str {
    p.rsplit('/').next().unwrap_or_default()
}

/// Prints `s` as one shell word, as Bash's printf %q does, so that a printed
/// command can be pasted (AD-70)
pub fn sh_word(s: &str) -> String {
    if s.is_empty() {
        return "''".into();
    }
    if s.chars().any(char::is_control) {
        return ansi_c(s);
    }
    let mut out = String::new();
    for (i, c) in s.chars().enumerate() {
        let special = " !\"$&'()*,;<>?[\\]^`{|}".contains(c) || (i == 0 && "~#".contains(c));
        if special {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

/// The $'...' form of `s`
fn ansi_c(s: &str) -> String {
    let mut out = String::from("$'");
    for c in s.chars() {
        match c {
            '\n' => out.push_str("\\n"),
            '\t' => out.push_str("\\t"),
            '\r' => out.push_str("\\r"),
            '\x1b' => out.push_str("\\E"),
            '\'' | '\\' => out.extend(['\\', c]),
            c if c.is_control() => out.push_str(&format!("\\{:03o}", c as u32)),
            c => out.push(c),
        }
    }
    out + "'"
}

/// The number of the line that holds byte `at` of `text`
pub fn line_at(text: &str, at: usize) -> usize {
    let before = &text.as_bytes()[..at.min(text.len())];
    before.iter().filter(|b| **b == b'\n').count() + 1
}

/// Text in quotes for a message, as Bash's ${name@Q} does
pub fn quoted(s: &str) -> String {
    if s.chars().any(char::is_control) {
        ansi_c(s)
    } else {
        format!("'{}'", s.replace('\'', "'\\''"))
    }
}

// --- files ---

/// The lowercase hex SHA-256 of `text`
pub fn sha256_text(text: &str) -> String {
    let hash = Sha256::digest(text.as_bytes());
    hash.iter().map(|b| format!("{b:02x}")).collect()
}

/// The lowercase hex SHA-256 of file `p`
pub fn sha256(p: &str) -> Result<String> {
    let mut f = fs::File::open(p).or_fail(format!("cannot hash {p}"))?;
    let mut h = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = f.read(&mut buf).or_fail(format!("cannot hash {p}"))?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(h.finalize().iter().map(|b| format!("{b:02x}")).collect())
}

pub fn read(p: &str) -> Result<String> {
    let bytes = fs::read(p).or_fail(format!("cannot read {p}"))?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

pub fn write(p: &str, text: &str) -> Result<()> {
    fs::write(p, text).or_fail(format!("cannot write {p}"))
}

/// Writes a file by a rename, so that no other command reads half of it
pub fn write_atomic(p: &str, text: &str) -> io::Result<()> {
    let tmp = format!("{p}.new");
    fs::write(&tmp, text)
        .and_then(|()| fs::rename(&tmp, p))
        .inspect_err(|_| {
            let _ = fs::remove_file(&tmp);
        })
}

pub fn mkdir(p: &str) -> Result<()> {
    fs::create_dir_all(p).or_fail(format!("cannot create {p}"))
}

pub fn chmod(p: impl AsRef<Path>, mode: u32) -> io::Result<()> {
    fs::set_permissions(p, fs::Permissions::from_mode(mode))
}

/// The names in folder `dir`, sorted by their bytes; none for a missing folder
pub fn names(dir: &str) -> Vec<String> {
    let Ok(entries) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut v: Vec<String> = entries
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    v.sort();
    v
}

/// The regular files below folder `dir`, relative to it, sorted; no symlinks
pub fn files_below(dir: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut todo = vec![String::new()];
    while let Some(rel) = todo.pop() {
        for n in names(&format!("{dir}/{rel}")) {
            let p = format!("{rel}{n}");
            match fs::symlink_metadata(format!("{dir}/{p}")) {
                Ok(m) if m.is_dir() => todo.push(format!("{p}/")),
                Ok(m) if m.is_file() => out.push(p),
                _ => {}
            }
        }
    }
    out.sort();
    out
}

/// Gives the owner `bits` on `dir` and everything below it; never follows a
/// symlink, and ignores errors, as a removal follows
fn add_mode(dir: &Path, bits: u32) {
    let Ok(m) = fs::symlink_metadata(dir) else {
        return;
    };
    if m.is_symlink() {
        return;
    }
    let _ = chmod(dir, m.permissions().mode() & 0o7777 | bits);
    if m.is_dir() {
        for e in fs::read_dir(dir).into_iter().flatten().flatten() {
            add_mode(&e.path(), bits);
        }
    }
}

/// Removes `p`, which can be a folder without the permissions that a removal
/// needs, a file, or a symlink; ignores errors
pub fn remove_tree(p: impl AsRef<Path>) {
    let p = p.as_ref();
    if p.is_dir() && !p.is_symlink() {
        add_mode(p, 0o700);
        let _ = fs::remove_dir_all(p);
    } else {
        let _ = fs::remove_file(p);
    }
}

/// The version of a tool in a message
pub fn known(v: &str) -> &str {
    if v.is_empty() {
        "of unknown version"
    } else {
        v
    }
}

/// The hint for a missing or outdated tool `what` (a name, or a name and
/// version); it names no command, as the package managers differ
pub fn install_fix(what: &str) -> String {
    format!("install {what} with the package manager of your system")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_command_of_the_agent_has_limits() {
        let run = |script: &str, limit: u64| {
            let mut c = Command::new("sh");
            c.args(["-c", script]);
            feed_limited(c, b"in".to_vec(), Duration::from_millis(limit), 100).unwrap()
        };
        let o = run("cat; echo last >&2; exit 3", 20_000).unwrap();
        assert_eq!(
            (o.code, o.out.as_str(), o.err.as_str()),
            (3, "in", "last\n")
        );
        // much output: only its end stays
        let o = run(
            "i=0; while [ $i -lt 5000 ]; do echo $i; i=$((i+1)); done",
            20_000,
        )
        .unwrap();
        assert!(o.out.len() == 100 && o.out.ends_with("4999\n"));
        // no end, silent or not, also when a process is left behind
        let start = Instant::now();
        assert!(run("sleep 30", 200).is_none());
        assert!(run("while :; do echo x; done", 200).is_none());
        assert_eq!(run("sleep 30 & echo x", 20_000).unwrap().code, 0);
        assert!(start.elapsed() < Duration::from_secs(10));
    }

    #[test]
    fn versions_compare_number_by_number() {
        assert!(version_ge("2.48", "2.48"));
        assert!(version_ge("2.100.1", "2.48"));
        assert!(!version_ge("2.47.3", "2.48"));
        assert!(!version_ge("", "6.2"));
    }

    #[test]
    fn release_versions_have_a_number_and_a_tag() {
        assert_eq!(release_number("10.2.3"), Some([10, 2, 3]));
        assert_eq!(release_number("8"), Some([8, 0, 0]));
        assert!(release_number("10.0.0") > release_number("8"));
        assert!(release_number("10.10.0") > release_number("10.9.1"));
        for v in ["10.0.0-dev", "8-my_tag", "10.0", "v8", ""] {
            assert_eq!(release_number(v), None, "{v}");
        }
        assert_eq!(release_tag("10.0.0"), "10.0.0");
        assert_eq!(release_tag("8"), "v8");
    }

    #[test]
    fn shell_words_can_be_pasted() {
        assert_eq!(sh_word("/a/b-c"), "/a/b-c");
        assert_eq!(sh_word("/My App"), "/My\\ App");
        assert_eq!(sh_word("~x"), "\\~x");
        assert_eq!(sh_word("a\nb"), "$'a\\nb'");
        assert_eq!(sh_word(""), "''");
    }

    #[test]
    fn slashes_and_folders() {
        assert_eq!(clean_slashes("//a///b/"), "/a/b");
        assert_eq!(clean_slashes("/"), "/");
        assert!(within("/a/b", "/a"));
        assert!(within("/a", "/a"));
        assert!(!within("/ab", "/a"));
        assert_eq!(normalize("/a/./b/../c"), "/a/c");
    }

    #[test]
    fn only_the_user_enters_a_temp_folder() {
        let d = temp_dir("sbxctr.").tempdir().unwrap();
        assert_eq!(fs::metadata(d.path()).unwrap().mode() & 0o777, 0o700);
    }

    #[test]
    fn real_follows_links_and_keeps_missing_parts() {
        let d = tempfile::tempdir().unwrap();
        let root = fs::canonicalize(d.path()).unwrap();
        let root = root.to_str().unwrap();
        fs::create_dir(format!("{root}/x")).unwrap();
        std::os::unix::fs::symlink("x", format!("{root}/l")).unwrap();
        assert_eq!(
            real(&format!("{root}/l/no/../yes")),
            format!("{root}/x/yes")
        );
    }
}
