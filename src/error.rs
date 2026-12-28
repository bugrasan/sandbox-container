//! The one error type; `main` maps it to the exit codes of docs/spec-cli.md

pub type Result<T, E = Error> = std::result::Result<T, E>;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// ER-01: a usage error, exit 2; without a hint, the help topic is the hint
    #[error("{msg}")]
    Usage { msg: String, hint: Option<String> },
    /// ER-03: a runtime error, exit 1; without a hint, the general hint (HN-04)
    #[error("{msg}")]
    Fail {
        msg: String,
        hint: Option<String>,
        /// The last lines of a failed Git command, which only `init` shows (O54)
        detail: String,
    },
    /// Everything is printed already; only the exit status is left
    #[error("exit status {0}")]
    Exit(i32),
}

/// A problem with its hint, once it ends the command
impl From<(String, String)> for Error {
    fn from((msg, hint): (String, String)) -> Self {
        fail_hint(msg, hint)
    }
}

/// A usage error with the help topic as its hint
pub fn usage(msg: impl Into<String>) -> Error {
    Error::Usage {
        msg: msg.into(),
        hint: None,
    }
}

pub fn usage_hint(msg: impl Into<String>, hint: impl Into<String>) -> Error {
    Error::Usage {
        msg: msg.into(),
        hint: Some(hint.into()),
    }
}

/// A runtime error with the general hint
pub fn fail(msg: impl Into<String>) -> Error {
    Error::Fail {
        msg: msg.into(),
        hint: None,
        detail: String::new(),
    }
}

pub fn fail_hint(msg: impl Into<String>, hint: impl Into<String>) -> Error {
    Error::Fail {
        msg: msg.into(),
        hint: Some(hint.into()),
        detail: String::new(),
    }
}

/// The reason of an I/O error without Rust's "(os error n)"
pub fn reason(e: &std::io::Error) -> String {
    let s = e.to_string();
    s.split(" (os error").next().unwrap_or_default().to_string()
}

/// Turns an I/O error into a runtime error with a message of its own
pub trait IoContext<T> {
    fn or_fail(self, msg: impl std::fmt::Display) -> Result<T>;
}

impl<T> IoContext<T> for std::io::Result<T> {
    fn or_fail(self, msg: impl std::fmt::Display) -> Result<T> {
        self.map_err(|e| fail(format!("{msg}: {}", reason(&e))))
    }
}
