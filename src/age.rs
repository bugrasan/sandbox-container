//! The program age: it asks for the passphrase or the key itself, on the terminal.
//! Plain text goes only through pipes, so it is in no file and in no argument

use std::fs::File;
use std::io::{Read, Write};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use rustix::process::{Pid, Signal, kill_process};
use rustix::termios::{LocalModes, OptionalActions, QueueSelector, Termios};
use rustix::termios::{tcflush, tcgetattr, tcsetattr};

use crate::error::{IoContext, Result, fail, fail_hint};
use crate::sys;
use crate::ui::{err, errln};

/// The modes of the terminal; dropping it brings them back. A program that a signal
/// ends while it asks for a passphrase leaves a terminal that shows no input
struct Modes(Option<(File, Termios)>);

impl Modes {
    fn save() -> Modes {
        let tty = File::open("/dev/tty").ok();
        Modes(tty.and_then(|f| tcgetattr(&f).ok().map(|m| (f, m))))
    }
}

impl Drop for Modes {
    fn drop(&mut self) {
        if let Some((tty, modes)) = &self.0 {
            let _ = tcsetattr(tty, OptionalActions::Now, modes);
        }
    }
}

/// Ends a program that got a signal's worth of patience: TERM, then KILL
fn end(child: &mut Child) {
    if let Some(pid) = Pid::from_raw(child.id() as i32) {
        let _ = kill_process(pid, Signal::TERM);
    }
    let start = Instant::now();
    while matches!(child.try_wait(), Ok(None)) {
        if start.elapsed() > Duration::from_secs(2) {
            let _ = child.kill();
            break;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    let _ = child.wait();
}

/// Runs age with `input` and returns its output, or none when it fails; its
/// messages and questions go to the terminal. INT and TERM end it at once
fn run(args: &[&str], input: Option<&str>) -> Result<Option<Vec<u8>>> {
    let modes = Modes::save();
    let mut child = Command::new("age")
        .args(args)
        .stdin(match input {
            Some(_) => Stdio::piped(),
            None => Stdio::inherit(),
        })
        .stdout(Stdio::piped())
        .spawn()
        .or_fail("cannot start age")?;
    let (stdin, stdout) = (child.stdin.take(), child.stdout.take());
    std::thread::scope(|s| {
        s.spawn(|| {
            if let (Some(mut pipe), Some(text)) = (stdin, input) {
                // age ends early when it fails, and says why
                let _ = pipe.write_all(text.as_bytes());
            }
        });
        let out = s.spawn(|| {
            let mut buf = Vec::new();
            let read = stdout.map(|mut p| p.read_to_end(&mut buf));
            read.is_some_and(|r| r.is_ok()).then_some(buf)
        });
        let status = loop {
            if let Err(e) = sys::interrupted() {
                end(&mut child);
                drop(modes);
                errln("");
                return Err(e);
            }
            if let Some(status) = child.try_wait().or_fail("cannot wait for age")? {
                break status;
            }
            std::thread::sleep(Duration::from_millis(20));
        };
        let out = out.join().ok().flatten();
        Ok(out.filter(|_| status.success()))
    })
}

/// Whether the header of an age file asks for a passphrase
fn has_passphrase(file: &str) -> bool {
    let mut head = Vec::new();
    let read = File::open(file).and_then(|f| f.take(64).read_to_end(&mut head));
    read.is_ok() && head.starts_with(b"age-encryption.org/v1\n-> scrypt ")
}

/// The text in the age file `file`
pub fn decrypt(file: &str, identity: Option<&str>) -> Result<String> {
    errln(&format!("Decrypting {file}"));
    // age refuses a key for a file with a passphrase; this is the way from one to
    // the other
    let identity = identity.filter(|_| !has_passphrase(file));
    let mut args = vec!["-d"];
    args.extend(identity.iter().flat_map(|i| ["-i", i]));
    args.push(file);
    let out = run(&args, None)?.ok_or_else(|| {
        let hint = match identity {
            Some(i) => format!("see the message of age above; age_identity is {i}"),
            None => "see the message of age above, and run the command again; a file for a key needs age_identity".into(),
        };
        fail_hint(format!("cannot decrypt {file}"), hint)
    })?;
    String::from_utf8(out).map_err(|_| fail(format!("{file} holds no text")))
}

/// `text` encrypted for the key of `identity`, or with a new passphrase
pub fn encrypt(text: &str, identity: Option<&str>) -> Result<Vec<u8>> {
    errln(match identity {
        Some(_) => "Encrypting the credentials for your key",
        None => "Encrypting the credentials with a passphrase, a new one or the same as before",
    });
    let args = match identity {
        Some(i) => vec!["-e", "-i", i],
        None => vec!["-p"],
    };
    run(&args, Some(text))?.ok_or_else(|| {
        fail_hint(
            "cannot encrypt the credentials; nothing is changed",
            "see the message of age above, and run the command again",
        )
    })
}

/// Asks for a secret, which the terminal does not show; without a terminal, reads
/// it from stdin
pub fn ask_secret(question: &str) -> Result<String> {
    if !sys::stdin_is_tty() {
        return sys::read_line();
    }
    let stdin = rustix::stdio::stdin();
    let modes = Modes::save();
    let mut quiet = tcgetattr(stdin).map_err(|_| fail("cannot read the modes of the terminal"))?;
    // ICANON: the terminal cuts a line at 4095 characters, without a word
    quiet
        .local_modes
        .remove(LocalModes::ECHO | LocalModes::ICANON);
    tcsetattr(stdin, OptionalActions::Now, &quiet)
        .map_err(|_| fail("cannot hide the input of the terminal"))?;
    err(question);
    let secret = sys::read_line();
    let more = sys::stdin_has_input();
    // the rest of a paste would answer the next question, the one for the passphrase
    let _ = tcflush(stdin, QueueSelector::IFlush);
    drop(modes);
    errln("");
    let secret = secret?;
    if more {
        return Err(fail_hint(
            "the input has more than one line",
            "copy the secret as one line; a narrow terminal breaks it into several",
        ));
    }
    Ok(edited(&secret))
}

/// What is left of typed text after Backspace and Ctrl-U, which the terminal does not
/// apply here
fn edited(typed: &str) -> String {
    let mut out = String::new();
    for c in typed.chars() {
        match c {
            '\x7f' | '\x08' => {
                out.pop();
            }
            '\x15' => out.clear(),
            c => out.push(c),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn typed_text_can_be_corrected() {
        assert_eq!(edited("ab\x7fc"), "ac");
        assert_eq!(edited("\x7fab\x15cd\x08"), "c");
    }
}
