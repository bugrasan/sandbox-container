//! The lifecycle lock (CMD-33): a folder with the owner PID in its file "pid";
//! a recovery claim is the sibling folder "<lock>.recover". Nothing is ever
//! deleted recursively

use std::fs;
use std::path::Path;

use rustix::io::Errno;
use rustix::process::{Pid, test_kill_process};

use crate::app::App;
use crate::error::{Result, fail, fail_hint};
use crate::sys;

pub struct Lock {
    dir: String,
}

fn hint(dir: &str) -> String {
    format!("if no lifecycle command runs, remove {dir} by hand and run the command again")
}

fn owner(dir: &str) -> String {
    sys::read(&format!("{dir}/pid"))
        .map(|s| s.trim_end().to_string())
        .unwrap_or_default()
}

/// Whether process `pid` runs; none when the answer is unclear, such as a
/// permission error. Only "no such process" means that it is gone
fn alive(pid: &str) -> Option<bool> {
    let pid = Pid::from_raw(pid.parse().ok().filter(|p| *p > 0)?)?;
    match test_kill_process(pid) {
        Ok(()) => Some(true),
        Err(Errno::SRCH) => Some(false),
        Err(_) => None,
    }
}

impl Lock {
    /// Takes over the lock of a dead owner. Returns when the caller should try
    /// again; fails when the lock is live or its state is unclear. The claim lies
    /// outside the lock, so one command recovers at a time and the claim outlives
    /// the lock it removes
    fn recover(dir: &str) -> Result<()> {
        let claim = format!("{dir}.recover");
        let mut pid = String::new();
        for _ in 0..3 {
            if !sys::is_dir(dir) {
                return Ok(());
            }
            pid = owner(dir);
            if !pid.is_empty() {
                break;
            }
            sys::sleep(1)?;
        }
        if !sys::is_dir(dir) {
            return Ok(());
        }
        if pid.is_empty() {
            return Err(fail_hint(format!("lock {dir} has no owner PID"), hint(dir)));
        }
        match alive(&pid) {
            Some(true) => {
                return Err(fail_hint(
                    format!("another lifecycle command is running (PID {pid})"),
                    "wait until it ends, then run the command again",
                ));
            }
            None => {
                return Err(fail_hint(
                    format!("cannot tell whether the owner of lock {dir} (PID '{pid}') still runs"),
                    hint(dir),
                ));
            }
            Some(false) => {}
        }
        if let Some(e) = sys::names(dir).iter().find(|e| *e != "pid") {
            return Err(fail_hint(
                format!("lock {dir} holds the unexpected entry '{e}'"),
                hint(dir),
            ));
        }
        if fs::create_dir(&claim).is_err() {
            for _ in 0..20 {
                if !sys::is_dir(&claim) {
                    return Ok(());
                }
                sys::sleep(1)?;
            }
            return Err(fail_hint(
                format!("recovery claim {claim} is abandoned"),
                "if no lifecycle command runs, remove it by hand and run the command again",
            ));
        }
        // the claim is ours: confirm that the owner is still the dead one
        let again = owner(dir);
        if again == pid && alive(&again) == Some(false) {
            let removed = fs::remove_file(format!("{dir}/pid")).and_then(|()| fs::remove_dir(dir));
            if removed.is_err() {
                let _ = fs::remove_dir(&claim);
                return Err(fail_hint(
                    format!("cannot remove the stale lock {dir}"),
                    hint(dir),
                ));
            }
        }
        fs::remove_dir(&claim)
            .map_err(|_| fail(format!("cannot remove the recovery claim {claim}")))
    }

    fn acquire(local: &str) -> Result<Lock> {
        let dir = format!("{local}/.lifecycle.lock");
        sys::mkdir(local)?;
        for _ in 0..5 {
            if fs::create_dir(&dir).is_ok() {
                if fs::write(format!("{dir}/pid"), format!("{}\n", std::process::id())).is_err() {
                    let _ = fs::remove_dir(&dir);
                    return Err(fail(format!("cannot write {dir}/pid")));
                }
                return Ok(Lock { dir });
            }
            if !sys::is_dir(local) {
                return Err(fail(format!("{local} missing")));
            }
            Lock::recover(&dir)?;
        }
        Err(fail_hint(format!("cannot take the lock {dir}"), hint(&dir)))
    }

    /// Removes the lock if this process owns it; false when that fails
    fn remove(&self) -> bool {
        if owner(&self.dir) != std::process::id().to_string() {
            return true;
        }
        let _ = fs::remove_file(format!("{}/pid", self.dir));
        fs::remove_dir(&self.dir).is_ok() || !Path::new(&self.dir).exists()
    }
}

impl App {
    pub fn acquire_lock(&mut self) -> Result<()> {
        self.lock = Some(Lock::acquire(&self.local_dir())?);
        Ok(())
    }

    pub fn release_lock(&mut self) {
        if let Some(lock) = self.lock.take()
            && !lock.remove()
        {
            self.ui
                .warn(format!("cannot remove lock {}", lock.dir), hint(&lock.dir));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_dead_owner_is_recovered_and_a_live_one_is_not() {
        let d = tempfile::tempdir().unwrap();
        let local = d.path().to_str().unwrap();
        let lock = Lock::acquire(local).unwrap();
        let e = Lock::acquire(local).err().unwrap().to_string();
        assert!(e.contains("another lifecycle command is running"), "{e}");
        // above the largest PID of Linux and macOS
        fs::write(format!("{}/pid", lock.dir), "99999999\n").unwrap();
        let lock = Lock::acquire(local).unwrap();
        assert!(lock.remove());
        assert!(!Path::new(&lock.dir).exists());
    }
}
