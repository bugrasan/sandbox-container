//! Console output: form, width, and color (OUT-04, OUT-11 to OUT-14), errors
//! and hints (HN), and status lines (OUT-01 to OUT-08) of docs/spec-cli.md

use std::io::{IsTerminal, Write};

use crate::app::prog;
use crate::config;
use crate::error::{Error, usage_hint};
use crate::sys::{self, env, re};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Ok,
    Skip,
    Warn,
    Err,
    Work,
}

/// The streams, as indexes of `Ui::form` and `Ui::width`
const OUT: usize = 0;
const ERR: usize = 1;

const RED: &str = "31";
const CYAN: &str = "36";
const ORANGE: &str = "38;5;208";

#[derive(Clone, Copy, PartialEq, Eq)]
enum WarnMode {
    Now,
    /// Collect until `warn_flush`, so a hint shared by warnings comes once
    Hold,
}

#[derive(Clone)]
struct Line {
    kind: Kind,
    obj: String,
    word: String,
    details: String,
    hint: String,
}

enum Held {
    Text(String),
    Line(Line),
}

/// A message with its hint
pub type Message = (String, String);

pub struct Ui {
    /// Words and topic of a usage error
    pub cmd_name: String,
    pub see: String,
    /// The value of the option --console
    pub console: Option<String>,
    /// `hints` of the loaded user file (HN-02)
    pub conf_hints: Option<String>,
    /// CM-09: config validate reports problems as status lines, not errors
    pub report: bool,
    /// The subject of the error lines of a report, and whether there was one
    pub subject: String,
    pub failed: bool,
    /// The prefix of a dry run (OUT-10)
    pub dry: &'static str,
    /// A --diff run changes nothing, so it prints no status lines
    pub mute: bool,

    tty: Option<[bool; 2]>,
    width: [usize; 2],
    hints: Option<bool>,
    warn_mode: WarnMode,
    warns: Vec<Message>,
    /// 1 after a cell was cut, 2 after the user was told (OUT-13)
    cut: u8,
    // widths of the object and status columns and of the details; they grow
    obj_w: usize,
    word_w: usize,
    det_w: usize,
    /// The details column of the last tty line
    col: usize,
    hold: bool,
    held: Vec<Held>,
    /// An open tty working line (OUT-03), and whether it has a cut cell
    work: bool,
    work_cut: u8,
    /// The hint of the last printed line, until it is printed (HN-07)
    hint: String,
}

/// Text without control characters, except those of its layout: the agent names
/// files and repos, and a terminal would act on their escape sequences
pub fn printable(s: &str) -> String {
    // also what has no width, or turns the direction of the text around: a line could
    // look different from what it says
    let hidden = |c: char| {
        matches!(c, '\u{ad}' | '\u{61c}' | '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}'
            | '\u{2060}'..='\u{206f}' | '\u{feff}')
    };
    let bad = |c: char| hidden(c) || c.is_control() && c != '\n' && c != '\t';
    s.replace(bad, "?")
}

fn len(s: &str) -> usize {
    s.chars().count()
}

/// Prints to stdout; a reader that went away does not stop the command, which
/// may hold a lock or be in the middle of a change
pub fn out(s: &str) {
    let mut o = std::io::stdout().lock();
    let _ = o.write_all(s.as_bytes()).and_then(|()| o.flush());
}

pub fn outln(s: &str) {
    out(&format!("{s}\n"));
}

/// Prints to stderr; a closed terminal does not stop the cleanup of a command
pub fn err(s: &str) {
    let _ = std::io::stderr().write_all(s.as_bytes());
}

pub fn errln(s: &str) {
    err(&format!("{s}\n"));
}

/// OUT-14: the first line of `text` wrapped at blanks to `width` columns; new
/// lines start with `indent` spaces. Text in single quotes stays in one line,
/// also when it is longer; only with `brk` it breaks then
pub fn wrap(text: &str, width: usize, indent: usize, brk: bool) -> String {
    // a quote opens after a blank, '(', or the line start, and closes before a
    // blank, punctuation, or the line end; others are apostrophes
    let opens = re!(r"(?:^|\()'(.*)$");
    let closes = re!(r"'([\],.;:!?) ]|$)");
    let (first, tail) = text.split_at(text.find('\n').unwrap_or(text.len()));
    if len(first) <= width {
        return text.to_string();
    }
    let pad = " ".repeat(indent);
    let (mut done, mut line, mut unit) = (String::new(), None::<String>, String::new());
    let mut open = false;
    let mut rest = Some(first);
    while let Some(r) = rest {
        let (word, next) = match r.split_once(' ') {
            Some((w, n)) => (w, Some(n)),
            None => (r, None),
        };
        rest = next;
        if open {
            open = !closes.is_match(word);
        } else if let Some(c) = opens.captures(word) {
            // an unclosed quote is plain text
            open = !closes.is_match(&c[1]) && closes.is_match(next.unwrap_or_default());
        }
        unit.push_str(word);
        if open {
            unit.push(' ');
            continue;
        }
        let whole = std::mem::take(&mut unit);
        let parts: Vec<&str> = if brk && len(&whole) > width {
            whole.split_whitespace().collect()
        } else {
            vec![&whole]
        };
        for p in parts {
            line = Some(match line.take() {
                None => p.to_string(),
                Some(l) if len(&l) + 1 + len(p) <= width => format!("{l} {p}"),
                Some(l) => {
                    done.push_str(&l);
                    done.push('\n');
                    format!("{pad}{p}")
                }
            });
        }
    }
    done + &line.unwrap_or_default() + tail
}

/// Text `s` with each line after the first indented by `n` spaces
fn indent_rest(s: &str, n: usize) -> String {
    s.replace('\n', &format!("\n{}", " ".repeat(n)))
}

impl Ui {
    pub fn new() -> Self {
        Ui {
            cmd_name: String::new(),
            see: String::new(),
            console: None,
            conf_hints: None,
            report: false,
            subject: "settings".into(),
            failed: false,
            dry: "",
            mute: false,
            tty: None,
            width: [120; 2],
            hints: None,
            warn_mode: WarnMode::Now,
            warns: Vec::new(),
            cut: 0,
            obj_w: 0,
            word_w: 0,
            det_w: 0,
            col: 0,
            hold: false,
            held: Vec::new(),
            work: false,
            work_cut: 0,
            hint: String::new(),
        }
    }

    // --- form, width, and color ---

    /// OUT-04, OUT-11: sets the forms from --console, else SBXCTR_CONSOLE. An
    /// invalid option is a usage error, an invalid env value only warns; both
    /// print after the forms are set, as printing needs them
    pub fn console_mode(&mut self) -> Result<(), Error> {
        let var = env("SBXCTR_CONSOLE");
        let value = self.console.clone().or(var).unwrap_or("auto".into());
        let bad = !["auto", "tty", "plain"].contains(&value.as_str());
        let dumb = std::env::var("TERM").is_ok_and(|t| t == "dumb");
        let is_term = [
            std::io::stdout().is_terminal(),
            std::io::stderr().is_terminal(),
        ];
        let size = |fd: std::os::fd::BorrowedFd| {
            rustix::termios::tcgetwinsize(fd)
                .map(|s| s.ws_col as usize)
                .unwrap_or(0)
        };
        let cols = [size(rustix::stdio::stdout()), size(rustix::stdio::stderr())];
        let mut tty = [false; 2];
        for i in [OUT, ERR] {
            tty[i] = match value.as_str() {
                "tty" => true,
                "plain" => false,
                _ => is_term[i] && !dumb,
            };
            if tty[i] && is_term[i] && cols[i] > 0 {
                self.width[i] = cols[i].clamp(80, 120);
            }
        }
        self.tty = Some(tty);
        if bad && self.console.is_some() {
            return Err(usage_hint(
                format!("--console '{value}' is invalid"),
                "use auto, tty, or plain",
            ));
        }
        if bad {
            self.warn(
                format!("SBXCTR_CONSOLE is '{value}'; using auto"),
                "set SBXCTR_CONSOLE to auto, tty, or plain",
            );
        }
        Ok(())
    }

    fn is_tty(&mut self, stream: usize) -> bool {
        if self.tty.is_none() {
            // an early usage error: --console is not read yet, so only env counts
            let _ = self.console_mode();
        }
        self.tty.unwrap_or_default()[stream]
    }

    /// True when stdout has the tty form
    pub fn tty(&mut self) -> bool {
        self.is_tty(OUT)
    }

    /// The width of stdout
    pub fn columns(&self) -> usize {
        self.width[OUT]
    }

    fn has_color(&mut self, stream: usize) -> bool {
        let term = match stream {
            OUT => std::io::stdout().is_terminal(),
            _ => std::io::stderr().is_terminal(),
        };
        self.is_tty(stream) && term && std::env::var_os("NO_COLOR").is_none()
    }

    /// True when stdout gets color
    pub fn color(&mut self) -> bool {
        self.has_color(OUT)
    }

    fn put(&mut self, stream: usize, sgr: &str, s: &str) {
        let s = match self.has_color(stream) {
            true => format!("\x1b[{sgr}m{s}\x1b[0m"),
            false => s.to_string(),
        };
        if stream == OUT { outln(&s) } else { errln(&s) }
    }

    /// OUT-14: a message on stderr, wrapped in the tty form
    fn put_err(&mut self, sgr: &str, msg: &str) {
        let msg = printable(msg);
        let s = match self.is_tty(ERR) {
            true => wrap(&msg, self.width[ERR], 2, false),
            false => msg,
        };
        self.put(ERR, sgr, &s);
    }

    /// OUT-12: table cell `s`; in the tty form cut to `width` columns: a path
    /// at its start, as its end tells paths apart, other text at its end
    pub fn cell(&mut self, s: &str, width: usize) -> String {
        let n = len(s);
        if !self.is_tty(OUT) || n <= width {
            return s.to_string();
        }
        self.cut = self.cut.max(1);
        let keep = width.saturating_sub(3);
        let is_path = s.starts_with(['/', '~']) || (s.contains('/') && !s.contains([' ', '\t']));
        if is_path {
            format!("...{}", s.chars().skip(n - keep).collect::<String>())
        } else {
            format!("{}...", s.chars().take(keep).collect::<String>())
        }
    }

    /// OUT-13: the one hint about cut cells, below the table
    pub fn cut_hint(&mut self) {
        if self.cut == 1 && self.hints_on() {
            self.cut = 2;
            self.put(
                OUT,
                CYAN,
                "hint: use '--console plain' to see the full content",
            );
        }
    }

    // --- errors, warnings, and hints ---

    /// HN-02: env SBXCTR_HINTS, then [user] hints of the user file, read
    /// quietly when it is not loaded yet. An invalid value warns once
    pub fn hints_on(&mut self) -> bool {
        if let Some(h) = self.hints {
            return h;
        }
        // without a home folder there is no user file to read or to name
        let file = (env("XDG_CONFIG_HOME").is_some() || env("HOME").is_some())
            .then(config::user_config_path);
        let value = env("SBXCTR_HINTS")
            .or_else(|| self.conf_hints.clone().filter(|v| !v.is_empty()))
            .or_else(|| config::hints_of(file.as_deref()?))
            .unwrap_or("on".into());
        self.hints = Some(value != "off");
        if value != "on" && value != "off" {
            let var = "SBXCTR_HINTS";
            let fix = match file {
                Some(f) => format!("hints in [user] of {f}, or {var},"),
                None => var.into(),
            };
            // also while other warnings are held, as this one comes first
            let mode = std::mem::replace(&mut self.warn_mode, WarnMode::Now);
            self.check_warn(
                "settings",
                format!("hints '{value}' is invalid; using on"),
                format!("set {fix} to on or off"),
            );
            self.warn_mode = mode;
        }
        self.hints.unwrap_or(true)
    }

    /// HN-01: a hint on stderr
    pub fn print_hint(&mut self, hint: &str) {
        if !hint.is_empty() && self.hints_on() {
            self.put_err(CYAN, &format!("hint: {hint}"));
        }
    }

    /// HN-04: the hint of an error without a specific next step
    pub fn default_hint(&self) -> String {
        let topic = if self.see.is_empty() {
            String::new()
        } else {
            format!(" {}", self.see)
        };
        let run = prog();
        format!(
            "run '{run} config validate' to check the project, or '{run} help{topic}' for the command"
        )
    }

    /// HN-07: messages in a row with the same hint print it once, below the last
    fn print_messages(&mut self, kind: &str, sgr: &str, msgs: &[Message]) {
        if msgs.is_empty() {
            return;
        }
        // both can warn on their first call, so they come before the first line
        self.is_tty(ERR);
        self.hints_on();
        self.close_work();
        let mut last = "";
        for (msg, hint) in msgs {
            if hint != last {
                self.print_hint(last);
            }
            last = hint;
            self.put_err(sgr, &format!("{}: {kind}: {msg}", prog()));
        }
        self.print_hint(last);
    }

    /// Prints problems as errors, each with its hint
    pub fn errors(&mut self, msgs: &[Message]) {
        self.print_messages("error", RED, msgs);
    }

    pub fn warn(&mut self, msg: impl Into<String>, hint: impl Into<String>) {
        let m = (msg.into(), hint.into());
        match self.warn_mode {
            WarnMode::Hold => self.warns.push(m),
            WarnMode::Now => self.print_messages("warning", ORANGE, &[m]),
        }
    }

    pub fn warn_hold(&mut self) {
        self.warn_mode = WarnMode::Hold;
    }

    pub fn warn_flush(&mut self) {
        self.warn_mode = WarnMode::Now;
        let w = std::mem::take(&mut self.warns);
        self.print_messages("warning", ORANGE, &w);
    }

    /// Prints the error that ends the command and returns the exit status
    pub fn finish(&mut self, e: &Error) -> i32 {
        match e {
            Error::Exit(code) => {
                self.close_work();
                *code
            }
            Error::Usage { msg, hint } => {
                let topic = if self.see.is_empty() { "" } else { " " };
                let hint = hint
                    .clone()
                    .unwrap_or_else(|| format!("see '{} help{topic}{}'", prog(), self.see));
                let cmd = match self.cmd_name.as_str() {
                    "" => String::new(),
                    c => format!("{c}: "),
                };
                self.errors(&[(format!("{cmd}{msg}"), hint)]);
                2
            }
            Error::Fail { msg, hint, .. } => {
                self.end_before_error();
                let hint = hint.clone().unwrap_or_else(|| self.default_hint());
                self.errors(&[(msg.clone(), hint)]);
                1
            }
        }
    }

    /// Before an error exit: the held warnings, an open working line, and the
    /// status lines come before the error
    pub fn end_before_error(&mut self) {
        if self.warn_mode == WarnMode::Hold {
            self.warn_flush();
        }
        self.close_work();
        self.end();
    }

    // --- checks shared by up and config validate (CM-09) ---

    /// A failed check: an error, or with `report` an error status line
    pub fn problem(
        &mut self,
        msg: impl Into<String>,
        hint: impl Into<String>,
    ) -> Result<(), Error> {
        let (msg, hint) = (msg.into(), hint.into());
        if !self.report {
            return Err(crate::error::fail_hint(msg, hint));
        }
        let subject = self.subject.clone();
        self.line(Kind::Err, &subject, "Error", &msg, &hint);
        self.failed = true;
        Ok(())
    }

    /// OUT-08: a warning of a check; it never changes the exit status
    pub fn check_warn(&mut self, subject: &str, msg: impl Into<String>, hint: impl Into<String>) {
        if self.report {
            self.line(Kind::Warn, subject, "Warning", &msg.into(), &hint.into());
        } else {
            self.warn(msg, hint);
        }
    }

    // --- status lines ---

    /// Widens the tty columns for objects and status words known up front
    pub fn columns_for<S: AsRef<str>>(&mut self, objects: &[S], words: &[&str]) {
        for o in objects {
            self.obj_w = self.obj_w.max(len(self.dry) + len(o.as_ref()));
        }
        for w in words {
            self.word_w = self.word_w.max(len(w));
        }
    }

    /// OUT-12: reserves width for details and hint: that of their longest line,
    /// at most 40 columns, less the dry-run prefix, which else would leave so
    /// little for the object that file names look the same
    fn need(&mut self, details: &str, hint: &str) {
        let max = 40 - len(self.dry);
        let hint = if hint.is_empty() {
            String::new()
        } else {
            format!("hint: {hint}")
        };
        for l in details.lines().chain(hint.lines()) {
            self.det_w = self.det_w.max(len(l).min(max));
        }
    }

    /// OUT-01, OUT-12: the tty line, at most W columns wide: the object leaves
    /// room for details; the details of warnings and errors wrap, as they say
    /// what is wrong, others are cut
    fn row(&mut self, glyph: &str, l: &Line) -> String {
        self.need(&l.details, "");
        self.obj_w = self.obj_w.max(len(&l.obj));
        self.word_w = self.word_w.max(len(&l.word));
        let w = self.width[OUT];
        // a line is ' <glyph> ', the object, 2 blanks, the word, 2 blanks, details
        let gaps = if self.det_w > 0 { self.det_w + 7 } else { 5 };
        let ow = w.saturating_sub(self.word_w + gaps).min(self.obj_w);
        let obj = l.obj.strip_prefix(self.dry).unwrap_or(&l.obj).to_string();
        let obj = self.cell(&obj, ow.saturating_sub(len(self.dry)));
        let obj = format!("{}{obj}", self.dry);
        let row = format!(" {glyph} {obj:<ow$}  {}", l.word);
        self.col = ow + self.word_w + 7;
        if l.details.is_empty() {
            return row;
        }
        let max = w.saturating_sub(self.col);
        let details: Vec<String> = l
            .details
            .split('\n')
            .map(|d| match l.kind {
                Kind::Warn | Kind::Err => wrap(d, max, 0, true),
                _ => self.cell(d, max),
            })
            .collect();
        let gap = " ".repeat(self.word_w - len(&l.word));
        format!("{row}{gap}  {}", indent_rest(&details.join("\n"), self.col))
    }

    fn print_line(&mut self, l: Line) {
        // another hint of the line before comes first (HN-07)
        if l.hint != self.hint {
            self.print_line_hint();
        }
        if !self.tty() {
            // later lines of the details start under the details
            let det = indent_rest(&l.details, len(&l.obj) + len(&l.word) + 2);
            let gap = if det.is_empty() { "" } else { " " };
            outln(&format!("{} {}{gap}{det}", l.obj, l.word));
        } else {
            let (glyph, sgr) = match l.kind {
                Kind::Ok => ("✔", "32"),
                Kind::Warn => ("!", "33"),
                Kind::Err => ("✘", RED),
                _ => ("-", ""),
            };
            // the hint will need the details column, so the line leaves room
            self.need("", &l.hint);
            let glyph = match !sgr.is_empty() && self.color() {
                true => format!("\x1b[{sgr}m{glyph}\x1b[0m"),
                false => glyph.to_string(),
            };
            let row = self.row(&glyph, &l);
            let erase = if std::mem::take(&mut self.work) {
                "\r\x1b[2K"
            } else {
                ""
            };
            outln(&format!("{erase}{row}"));
        }
        self.hint = l.hint;
    }

    /// OUT-08: the kept hint on stdout, in the tty form in the details column.
    /// Quoted commands stay whole; when one is wider than that column, the hint
    /// starts further left, as the terminal would break the command at its edge
    fn print_line_hint(&mut self) {
        let hint = std::mem::take(&mut self.hint);
        if hint.is_empty() || !self.hints_on() {
            return;
        }
        let mut text = format!("hint: {hint}");
        if self.tty() {
            let (w, mut col) = (self.width[OUT], self.col);
            let wrapped = wrap(&text, w.saturating_sub(col), 0, false);
            for l in wrapped.lines() {
                col = col.min(w.saturating_sub(len(l)));
            }
            // 3 is the column of the object; only a command wider than W is too wide
            col = col.max(3);
            text = format!("{}{}", " ".repeat(col), indent_rest(&wrapped, col));
        }
        self.put(OUT, CYAN, &text);
    }

    /// OUT-01: one status line; for warnings and errors with a hint (OUT-08)
    pub fn line(&mut self, kind: Kind, obj: &str, word: &str, details: &str, hint: &str) {
        if self.mute {
            return;
        }
        let l = Line {
            kind,
            obj: printable(&format!("{}{obj}", self.dry)).replace('\n', "?"),
            word: word.into(),
            details: printable(details),
            hint: printable(hint),
        };
        if self.hold && self.tty() {
            self.held.push(Held::Line(l));
            return;
        }
        self.print_line(l);
        // in hold mode the next line may have the same hint (HN-07)
        if !self.hold {
            self.print_line_hint();
        }
    }

    pub fn ok(&mut self, obj: &str, word: &str, details: &str) {
        self.line(Kind::Ok, obj, word, details, "");
    }

    /// A line of other text among status lines, in order in hold mode
    pub fn text(&mut self, s: &str) {
        if self.hold && self.tty() {
            self.held.push(Held::Text(s.into()));
        } else {
            self.print_line_hint();
            outln(s);
        }
    }

    /// Buffers tty lines until `flush`, so a command whose objects are known
    /// only at its end still lines up its columns; plain lines never wait
    pub fn hold(&mut self) {
        self.hold = true;
    }

    fn flush(&mut self) {
        self.hold = false;
        let held = std::mem::take(&mut self.held);
        for h in &held {
            if let Held::Line(l) = h {
                self.obj_w = self.obj_w.max(len(&l.obj));
                self.word_w = self.word_w.max(len(&l.word));
                self.need(&l.details, &l.hint);
            }
        }
        for h in held {
            match h {
                Held::Text(t) => {
                    self.print_line_hint();
                    outln(&t);
                }
                Held::Line(l) => self.print_line(l),
            }
        }
        self.print_line_hint();
    }

    /// Ends the status lines of a command
    pub fn end(&mut self) {
        self.flush();
        self.cut_hint();
    }

    /// OUT-03: the working line of a slow step; plain prints a line, tty leaves
    /// it open for the status line to erase
    pub fn working(&mut self, obj: &str, word: &str, details: &str) {
        self.print_line_hint();
        let l = Line {
            kind: Kind::Work,
            obj: printable(&format!("{}{obj}", self.dry)).replace('\n', "?"),
            word: word.into(),
            details: printable(details),
            hint: String::new(),
        };
        if !self.tty() {
            outln(format!("{} {word} {details}", l.obj).trim_end());
            return;
        }
        // held lines come first, then hold mode goes on
        if !self.held.is_empty() {
            self.flush();
            self.hold = true;
        }
        let cut = std::mem::take(&mut self.cut);
        let row = self.row("…", &l);
        out(&row);
        self.work = true;
        // its cut cell counts only when the line stays
        self.work_cut = std::mem::replace(&mut self.cut, cut);
    }

    /// OUT-03: ends an open working line before any other output, so it stays
    /// as a line of its own as in the plain form
    pub fn close_work(&mut self) {
        if std::mem::take(&mut self.work) {
            out("\n");
            if self.cut == 0 {
                self.cut = self.work_cut;
            }
        }
    }

    /// OUT-05: label lines; the values start after the colon of the longest label
    pub fn labels(&self, pairs: &[(&str, &str)]) {
        let w = pairs.iter().map(|(l, _)| len(l)).max().unwrap_or(0) + 1;
        for (label, value) in pairs {
            outln(&format!("{:<w$} {value}", format!("{label}:")));
        }
    }

    /// Label `label` in `w` columns, then `value`; in the tty form both are cut
    /// to fit (OUT-12), but `mark` after the value stays whole
    pub fn show(&mut self, w: usize, label: &str, value: &str, mark: &str) {
        let label = self.cell(label, w - 1);
        let value = self.cell(value, self.width[OUT].saturating_sub(w + len(mark)));
        outln(&format!("{label:<w$}{value}{mark}"));
    }

    /// Reports problems: as status lines in a report, else as errors that end the
    /// command
    pub fn problems(&mut self, problems: &[Message]) -> Result<(), Error> {
        if self.report {
            for (msg, hint) in problems {
                self.problem(msg, hint)?;
            }
        } else if !problems.is_empty() {
            self.end_before_error();
            self.errors(problems);
            return Err(Error::Exit(1));
        }
        Ok(())
    }

    /// Asks a yes or no question; any other answer than y or yes is no
    pub fn confirm(&mut self, question: &str) -> Result<bool, Error> {
        let answer = self.ask(question)?.to_lowercase();
        Ok(answer == "y" || answer == "yes")
    }

    /// Asks a question on stderr and reads the answer
    pub fn ask(&mut self, question: &str) -> Result<String, Error> {
        err(question);
        sys::read_line()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wrap_breaks_at_blanks_and_keeps_quoted_commands() {
        assert_eq!(wrap("aaa bbb ccc", 7, 2, false), "aaa bbb\n  ccc");
        assert_eq!(
            wrap("run 'a b c d' now", 8, 0, false),
            "run\n'a b c d'\nnow"
        );
        assert_eq!(wrap("run 'a b c d' now", 8, 0, true), "run 'a b\nc d' now");
        // an apostrophe opens no quote
        assert_eq!(
            wrap("the agent's own file", 11, 0, false),
            "the agent's\nown file"
        );
        // the cases of the bats suite (OUT-14)
        assert_eq!(
            wrap("run 'one two three' now", 12, 2, false),
            "run\n  'one two three'\n  now"
        );
        assert_eq!(
            wrap("use it ('one two three'), then go", 12, 2, false),
            "use it\n  ('one two three'),\n  then go"
        );
        assert_eq!(
            wrap("the agent's old file isn't here", 12, 2, false),
            "the agent's\n  old file\n  isn't here"
        );
        assert_eq!(
            wrap("an 'open quote goes on", 12, 2, false),
            "an 'open\n  quote goes\n  on"
        );
        assert_eq!(
            wrap("a verylongwordhere b", 8, 2, false),
            "a\n  verylongwordhere\n  b"
        );
        assert_eq!(
            wrap("one two three\n  a command that is long", 9, 2, false),
            "one two\n  three\n  a command that is long"
        );
        assert_eq!(
            wrap("run 'one two three' now", 12, 0, true),
            "run 'one two\nthree' now"
        );
        assert_eq!(
            wrap("short\n  as is, however long", 6, 0, false),
            "short\n  as is, however long"
        );
    }

    #[test]
    fn names_cannot_control_the_terminal() {
        assert_eq!(printable("a\x1b]0;x\x07b\u{9b}2J\r"), "a?]0;x?b?2J?");
        assert_eq!(printable("one\n\ttwo é"), "one\n\ttwo é");
    }

    #[test]
    fn cells_are_cut_by_kind() {
        let mut ui = Ui::new();
        ui.tty = Some([true, true]);
        assert_eq!(ui.cell("/a/long/path", 8), ".../path".to_string());
        assert_eq!(ui.cell("some long text", 8), "some ...");
        ui.tty = Some([false, false]);
        assert_eq!(ui.cell("some long text", 8), "some long text");
    }
}
