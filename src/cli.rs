//! The command line (docs/spec-cli.md): clap defines and parses it; this
//! module keeps the help layout and the error texts of the spec

use clap::builder::NonEmptyStringValueParser;
use clap::error::{ContextKind, ContextValue, ErrorKind};
use clap::{ArgAction, Args, Command, CommandFactory, FromArgMatches, Parser, Subcommand};

use crate::app::prog;
use crate::config;
use crate::error::{Result, usage};
use crate::sys::VERSION;
use crate::ui::{Ui, out, outln};

#[derive(Parser)]
#[command(
    name = "sbxctr",
    disable_help_flag = true,
    disable_help_subcommand = true
)]
struct Cli {
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Subcommand)]
pub enum Cmd {
    #[command(
        about = "Create a project folder with the base snapshot and the repo.",
        override_usage = "[--here|--dir <p>] [--name <n>] [--repo <url>] [options]"
    )]
    Init(InitArgs),
    #[command(
        about = "Show new versions of the base snapshot and the images, then ask and apply.",
        override_usage = "[--base] [--images] [--dry-run] [--yes]"
    )]
    Update(UpdateArgs),
    #[command(
        about = "Copy a base file to sbx-local/ to edit it, or accept a changed base.",
        override_usage = "[--ack] <file>"
    )]
    Shadow(ShadowArgs),
    #[command(
        about = "Show a 3-way merge of the shadow, its ancestor, and the base file.",
        override_usage = "<file>"
    )]
    Diff(Operands),
    #[command(
        about = "Run a command in a running container of this project (default: bash).",
        override_usage = "[--service agent|proxy] [--] [<command>...]",
        after_help = "  --                        end of options; the rest is the command\n"
    )]
    Exec(ExecArgs),
    #[command(
        about = "Open the terminal of an agent in a microVM, which has only this one.\n\
                 Ctrl-P, then Ctrl-Q leaves it, and the agent goes on.",
        override_usage = ""
    )]
    Attach(Common),
    #[command(
        about = "Copy files and folders of a container to a new folder in sbx-keep/.\n\
                 A path is absolute, or relative to the home folder of the agent.\n\
                 A copy can hold credentials.",
        override_usage = "[--service agent|proxy] [--force] <path>..."
    )]
    Keep(KeepArgs),
    #[command(
        about = "Print the shell completion script, or install it with --write.",
        override_usage = "bash|zsh [--aliases <list>] [--write [--force]]"
    )]
    Completion(CompletionArgs),
    #[command(
        about = "Install sbxctr.sh, the sbxctr and alias links, and shell completion.",
        override_usage = "[--install-dir <dir>] [--aliases <list>] [options]"
    )]
    Install(InstallArgs),
    #[command(
        about = "Show the short help, or help for a group or command.",
        override_usage = "[<group> | <command>]"
    )]
    Help(Operands),
    #[command(
        about = "Check the tools and settings on this host; starts nothing.\n\
                 Exit 1 if a required check fails.",
        override_usage = ""
    )]
    Doctor(Common),
    #[command(
        about = "Docker runtime; not implemented yet.",
        override_usage = "",
        alias = "docker"
    )]
    Dk {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    #[command(alias = "cf")]
    Config {
        #[command(subcommand)]
        cmd: ConfigCmd,
    },
    #[command(alias = "credential")]
    Cred {
        #[command(subcommand)]
        cmd: CredCmd,
    },
    #[command(alias = "podman")]
    Pm {
        #[command(subcommand)]
        cmd: RunCmd,
    },
    /// The commands of pm at top level follow the key runtime
    #[command(flatten)]
    Run(RunCmd),
}

#[derive(Subcommand)]
pub enum ConfigCmd {
    #[command(
        about = "Show effective values and where each one comes from.",
        override_usage = "[--user|--project]"
    )]
    Show(ScopeArgs),
    #[command(
        about = "Print the config file paths.",
        override_usage = "[--user|--project]"
    )]
    Path(ScopeArgs),
    #[command(
        about = "Write a commented config template.",
        override_usage = "--user|--project [--dry-run|--diff|--force]"
    )]
    Gen(GenArgs),
    #[command(
        about = "List every key with sections, default, and explanation.",
        override_usage = ""
    )]
    Keys(Common),
    #[command(
        about = "Check the config files; in a project also base, shadows, and mounts.",
        override_usage = "[--user|--project]"
    )]
    Validate(ScopeArgs),
    #[command(
        about = "Merge the folders of mnt-home/ into mounts of sbxctr.toml.",
        override_usage = "[--update|--force] [--diff]"
    )]
    Mounts(MountsArgs),
    #[command(
        about = "Show the CA of the proxy, and create a missing one.",
        override_usage = "[--replace]"
    )]
    Ca(CaArgs),
}

#[derive(Subcommand)]
pub enum CredCmd {
    #[command(
        about = "List the credential files, and which are enabled.",
        override_usage = "[--check]"
    )]
    List(CredListArgs),
    #[command(
        about = "Store the secret of a credential in the age file.",
        override_usage = "<credential>"
    )]
    Set(CredArgs),
    #[command(
        about = "Remove the secret of a credential from the age file.",
        override_usage = "<credential>"
    )]
    Unset(CredArgs),
    #[command(
        about = "Install credential files from a Git repository, and enable them; without a name, list them.",
        override_usage = "[--contrib | --all] [--yes] [<credential>...]"
    )]
    Install(CredInstallArgs),
    #[command(
        about = "Disable credential files, and remove them with their secrets.",
        override_usage = "[--yes] <credential>..."
    )]
    Remove(CredNamesArgs),
    #[command(
        about = "Enable credential files; the next up applies them.",
        override_usage = "[--yes] <credential>..."
    )]
    Enable(CredNamesArgs),
    #[command(
        about = "Disable credential files, at once when the proxy runs.",
        override_usage = "[--yes] <credential>..."
    )]
    Disable(CredNamesArgs),
    #[command(
        about = "Set the variables of the agent, and run the scripts there again.",
        override_usage = "[<credential>]"
    )]
    Provision(CredArgs),
}

#[derive(Subcommand)]
pub enum RunCmd {
    #[command(about = "Build the local images.", override_usage = "[--pull]")]
    Build(BuildArgs),
    #[command(
        about = "Start the sandbox.",
        override_usage = "[--build] [--allow-proxy-restart] [--allow-proxy-pull]"
    )]
    Up(UpArgs),
    #[command(about = "List the containers.", override_usage = "")]
    Ps(Common),
    #[command(about = "Stop the containers.", override_usage = "")]
    Stop(Common),
    #[command(about = "Start stopped containers.", override_usage = "")]
    Start(Common),
    #[command(
        about = "Remove the containers and their volumes.",
        override_usage = "[--now]"
    )]
    Down(DownArgs),
    #[command(
        about = "Check squid.conf with squid and restart the proxy.",
        override_usage = ""
    )]
    ProxyRestart(Common),
    #[command(about = "Run the acceptance tests.", override_usage = "")]
    Test(Common),
}

/// OUT-04: every command except help, dk, exec, and diff
#[derive(Args)]
pub struct Console {
    #[arg(
        long,
        value_name = "form",
        help = "output form: auto, tty, or plain",
        allow_hyphen_values = true
    )]
    pub console: Option<String>,
}

/// The options of a command without operands; `extra` is there for the error
#[derive(Args)]
pub struct Common {
    #[command(flatten)]
    pub con: Console,
    extra: Vec<String>,
}

#[derive(Args)]
pub struct Operands {
    pub args: Vec<String>,
}

#[derive(Args)]
pub struct InitArgs {
    #[arg(long, help = "use the current folder as the project folder")]
    pub here: bool,
    #[arg(
        long,
        value_name = "name",
        help = "project name; new folder: <code-dir>/<name>",
        allow_hyphen_values = true
    )]
    pub name: Option<String>,
    #[arg(
        long,
        value_name = "path",
        help = "new project folder; name: --name, else its basename",
        allow_hyphen_values = true
    )]
    pub dir: Option<String>,
    #[arg(
        long,
        value_name = "url",
        help = "repo to clone into mnt-workspaces/<repo>",
        allow_hyphen_values = true
    )]
    pub repo: Option<String>,
    #[arg(
        long,
        value_name = "path",
        help = "folder that holds projects; excludes --dir",
        value_parser = NonEmptyStringValueParser::new(),
        allow_hyphen_values = true
    )]
    pub code_dir: Option<String>,
    #[arg(
        long,
        value_name = "repo",
        help = "base repo: <owner>/<name>, Git URL, or path",
        allow_hyphen_values = true
    )]
    pub base_repo: Option<String>,
    #[arg(long, value_name = "ref", help = format!("base branch, tag, or commit (default {})", crate::sys::release_tag(&VERSION)), allow_hyphen_values = true)]
    pub base_ref: Option<String>,
    #[arg(long, help = "skip git worktree.useRelativePaths")]
    pub no_relative_worktrees: bool,
    #[arg(long, help = "ask for missing values and confirm the inputs")]
    pub interactive: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct UpdateArgs {
    #[arg(long, help = "only the base snapshot sbx-base/; needs no registry")]
    pub base: bool,
    #[arg(long, help = "only sbx-local/IMAGES.lock, for the installed base")]
    pub images: bool,
    #[arg(long, help = "update: change nothing; gen: print to stdout")]
    pub dry_run: bool,
    #[arg(long, short = 'y', help = "apply the changes without the question")]
    pub yes: bool,
    #[arg(long, hide = true)]
    pub rebuild: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct ShadowArgs {
    #[arg(long, help = "accept the current base file as the new ancestor")]
    pub ack: bool,
    #[command(flatten)]
    pub con: Console,
    pub args: Vec<String>,
}

#[derive(Args)]
pub struct ExecArgs {
    #[arg(
        long,
        value_name = "name",
        help = "service: agent (default) or proxy",
        allow_hyphen_values = true
    )]
    pub service: Option<String>,
    #[arg(trailing_var_arg = true)]
    pub args: Vec<String>,
}

#[derive(Args)]
pub struct KeepArgs {
    #[arg(
        long,
        value_name = "name",
        help = "service: agent (default) or proxy",
        allow_hyphen_values = true
    )]
    pub service: Option<String>,
    #[arg(long, help = "allow folders that also hold files of the image")]
    pub force: bool,
    #[command(flatten)]
    pub con: Console,
    pub args: Vec<String>,
}

#[derive(Args)]
pub struct CompletionArgs {
    #[arg(
        long,
        value_name = "list",
        help = "extra command names, comma-separated (key aliases)",
        allow_hyphen_values = true
    )]
    pub aliases: Option<String>,
    #[arg(long, help = "install into the user completion folder")]
    pub write: bool,
    #[arg(long, help = "allow tagged builds and replace existing targets")]
    pub force: bool,
    #[command(flatten)]
    pub con: Console,
    pub args: Vec<String>,
}

#[derive(Args)]
pub struct InstallArgs {
    #[arg(
        long,
        value_name = "dir",
        help = "target folder (default: install_dir key)",
        value_parser = NonEmptyStringValueParser::new(),
        allow_hyphen_values = true
    )]
    pub install_dir: Option<String>,
    #[arg(
        long,
        value_name = "list",
        help = "extra command names, comma-separated (key aliases)",
        allow_hyphen_values = true
    )]
    pub aliases: Option<String>,
    #[arg(
        long,
        value_name = "list",
        help = "shells for completion, comma-separated: bash, zsh",
        allow_hyphen_values = true
    )]
    pub completion: Option<String>,
    #[arg(long, help = "install no shell completion")]
    pub no_completion: bool,
    #[arg(long, help = "allow tagged builds and replace existing targets")]
    pub force: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct ScopeArgs {
    #[arg(long, help = "use the user file")]
    pub user: bool,
    #[arg(long, help = "use the project file")]
    pub project: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct GenArgs {
    #[arg(long, help = "use the user file")]
    pub user: bool,
    #[arg(long, help = "use the project file")]
    pub project: bool,
    #[arg(long, help = "update: change nothing; gen: print to stdout")]
    pub dry_run: bool,
    #[arg(long, help = "print a diff; write nothing")]
    pub diff: bool,
    #[arg(long, help = "overwrite an existing target; keep a backup")]
    pub force: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct MountsArgs {
    #[arg(long, help = "add new sources, and remove missing ones (default)")]
    pub update: bool,
    #[arg(long, help = "make the list new; keep a backup")]
    pub force: bool,
    #[arg(long, help = "print a diff; write nothing")]
    pub diff: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct CaArgs {
    #[arg(long, help = "make a new CA, valid for 100 days")]
    pub replace: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct CredListArgs {
    #[arg(long, help = "decrypt the age file, and show what is stored")]
    pub check: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct CredInstallArgs {
    #[arg(long, help = "the files of the community, from credentials-contrib/")]
    pub contrib: bool,
    #[arg(long, help = "list the files of both folders")]
    pub all: bool,
    #[arg(long, short = 'y', help = "go on without the question")]
    pub yes: bool,
    #[command(flatten)]
    pub con: Console,
    pub args: Vec<String>,
}

#[derive(Args)]
pub struct CredNamesArgs {
    #[arg(long, short = 'y', help = "go on without the question")]
    pub yes: bool,
    #[command(flatten)]
    pub con: Console,
    pub args: Vec<String>,
}

#[derive(Args)]
pub struct CredArgs {
    #[command(flatten)]
    pub con: Console,
    pub args: Vec<String>,
}

#[derive(Args)]
pub struct BuildArgs {
    #[arg(long, help = "pull newer base images")]
    pub pull: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct UpArgs {
    #[arg(long, help = "build the images first")]
    pub build: bool,
    #[arg(long, help = "make the shared proxy new although others use it")]
    pub allow_proxy_restart: bool,
    #[arg(long, help = "pull a newer image for the shared proxy")]
    pub allow_proxy_pull: bool,
    #[command(flatten)]
    common: Common,
}

#[derive(Args)]
pub struct DownArgs {
    #[arg(long, action = ArgAction::SetTrue, help = "stop fast; per-container timeout, default 3 s")]
    pub now: bool,
    #[command(flatten)]
    common: Common,
}

// --- parsing ---

/// The options that exclude each other, per command (OP-11)
fn exclusive(display: &str) -> &'static [(&'static str, &'static str)] {
    match display {
        "init" => &[("here", "dir"), ("here", "code-dir"), ("code-dir", "dir")],
        "update" => &[("rebuild", "dry-run"), ("yes", "dry-run")],
        "install" => &[("completion", "no-completion")],
        "cred install" => &[("contrib", "all")],
        "config show" | "config path" | "config validate" => &[("user", "project")],
        "config gen" => &[
            ("user", "project"),
            ("dry-run", "diff"),
            ("dry-run", "force"),
            ("diff", "force"),
        ],
        "config mounts" => &[("update", "force")],
        _ => &[],
    }
}

/// Parses the command line. None: the help is printed, and nothing is to do.
/// Sets the words of usage errors and the console form in `ui`
pub fn parse(ui: &mut Ui, argv: &[String]) -> Result<Option<Cmd>> {
    let Some(first) = argv.first() else {
        short_help();
        return Ok(None);
    };
    if ["-h", "--help", "-v", "--version"].contains(&first.as_str()) {
        if let Some(extra) = argv.get(1) {
            return Err(usage(format!("unexpected argument '{extra}'")));
        }
        match first.contains('h') {
            true => short_help(),
            false => outln(&crate::show::version_line()),
        }
        return Ok(None);
    }

    let root = Cli::command();
    let (mut leaf, mut rest, mut words) = (&root, argv, Vec::new());
    while let Some(sub) = rest.first().and_then(|w| leaf.find_subcommand(w)) {
        (leaf, rest) = (sub, &rest[1..]);
        words.push(sub.get_name().to_string());
    }
    let display = words.join(" ");
    ui.cmd_name = display.clone();
    ui.see = words
        .first()
        .filter(|w| *w != "help")
        .cloned()
        .unwrap_or_default();
    if leaf.has_subcommands() {
        if words.is_empty() {
            return Err(usage(format!("unknown command '{first}'")));
        }
        match rest.first().map(String::as_str) {
            None | Some("-h" | "--help") => group_help(&display),
            Some(w) => return Err(usage(format!("unknown command '{w}'"))),
        }
        return Ok(None);
    }
    if wants_help(leaf, rest) {
        command_help(&display, leaf);
        return Ok(None);
    }

    let matches = Cli::command()
        .try_get_matches_from(std::iter::once("sbxctr").chain(argv.iter().map(String::as_str)))
        .map_err(|e| usage(error_text(&e, rest)))?;
    let cmd = Cli::from_arg_matches(&matches)
        .map_err(|e| usage(e.to_string()))?
        .cmd;
    let mut given = &matches;
    while let Some((_, m)) = given.subcommand() {
        given = m;
    }
    if let Some(extra) = given
        .try_get_many::<String>("extra")
        .ok()
        .flatten()
        .and_then(|mut v| v.next())
    {
        return Err(usage(format!("unexpected argument '{extra}'")));
    }
    // OUT-04: an invalid --console is a usage error before any change; help
    // never needs the form, and completion takes the option only with --write
    ui.console = given
        .try_get_one::<String>("console")
        .ok()
        .flatten()
        .cloned();
    if !["help", "completion", "dk"].contains(&display.as_str()) {
        ui.console_mode()?;
    }
    check_exclusive(leaf, given, exclusive(&display))?;
    Ok(Some(cmd))
}

/// Fails on two given options that exclude each other; the first clash in
/// command-line order is named
fn check_exclusive(leaf: &Command, given: &clap::ArgMatches, pairs: &[(&str, &str)]) -> Result<()> {
    let mut opts: Vec<(usize, &str)> = leaf
        .get_arguments()
        .filter(|a| {
            given.value_source(a.get_id().as_str()) == Some(clap::parser::ValueSource::CommandLine)
        })
        .filter_map(|a| Some((given.index_of(a.get_id().as_str())?, a.get_long()?)))
        .collect();
    opts.sort();
    for (j, (_, b)) in opts.iter().enumerate() {
        for (_, a) in &opts[..j] {
            if pairs.contains(&(a, b)) || pairs.contains(&(b, a)) {
                return Err(usage(format!("--{a} and --{b} exclude each other")));
            }
        }
    }
    Ok(())
}

/// True when -h or --help comes before '--', and in exec before the command;
/// it wins over every error of the other arguments
fn wants_help(leaf: &Command, args: &[String]) -> bool {
    if leaf.get_name() == "dk" {
        return args.first().is_some_and(|a| a == "-h" || a == "--help");
    }
    let mut value = false;
    for a in args {
        match a.as_str() {
            "-h" | "--help" => return true,
            _ if value => value = false,
            "--" => return false,
            _ if a.starts_with("--") => {
                value = leaf
                    .get_arguments()
                    .any(|o| o.get_long() == a.strip_prefix("--") && o.get_action().takes_values());
            }
            _ if leaf.get_name() == "exec" && !(a.starts_with('-') && a.len() > 1) => return false,
            _ => {}
        }
    }
    false
}

/// The error text of the spec (ER-01, OP) for an error of clap
fn error_text(e: &clap::Error, args: &[String]) -> String {
    let arg = match e.get(ContextKind::InvalidArg) {
        Some(ContextValue::String(s)) => s.as_str(),
        Some(ContextValue::Strings(v)) => v.first().map_or("", String::as_str),
        _ => "",
    };
    // without the "<value>" behind the name
    let name = arg.split(' ').next().unwrap_or_default();
    match e.kind() {
        ErrorKind::UnknownArgument => {
            // clap names one letter of a group of short options
            let shown = match name.starts_with("--") {
                true => name,
                false => args
                    .iter()
                    .find(|a| a.starts_with('-') && a.contains(&name[1..]))
                    .map_or(name, |a| a),
            };
            format!("unknown option '{shown}'")
        }
        // short options never combine, so -yy is one unknown option
        ErrorKind::ArgumentConflict => {
            match args
                .iter()
                .find(|a| a.len() > 2 && a.starts_with('-') && !a.starts_with("--"))
            {
                Some(a) => format!("unknown option '{a}'"),
                None => format!("{name} given twice"),
            }
        }
        ErrorKind::TooManyValues => format!("{name} takes no value"),
        ErrorKind::InvalidValue | ErrorKind::TooFewValues | ErrorKind::WrongNumberOfValues => {
            format!("{name} needs a value")
        }
        _ => "cannot parse the arguments".into(),
    }
}

// --- help ---

fn short_help() {
    out(&include_str!("help/short.txt").replace("{prog}", prog()));
}

fn group_help(group: &str) {
    let text = match group {
        "pm" => include_str!("help/pm.txt"),
        "cred" => include_str!("help/cred.txt"),
        _ => include_str!("help/config.txt"),
    };
    out(&text
        .replace("{prog}", prog())
        .replace("{user_config}", &config::user_config_path()));
}

/// The help of one command from its clap definition; clap's own help has other
/// columns
fn command_help(display: &str, cmd: &Command) {
    let usage = cmd.clone().render_usage().to_string();
    let usage = format!(
        "{} {display} {}",
        prog(),
        usage.trim_start_matches("Usage:").trim()
    );
    let about = cmd.get_about().map(|a| a.to_string()).unwrap_or_default();
    let mut text = format!("Usage: {}\n\n{about}\n\nOptions:\n", usage.trim_end());
    for a in cmd.get_arguments().filter(|a| !a.is_hide_set()) {
        let Some(long) = a.get_long() else { continue };
        let short = a.get_short().map(|s| format!("-{s}, ")).unwrap_or_default();
        let value = match a
            .get_value_names()
            .filter(|_| a.get_action().takes_values())
        {
            Some([v, ..]) => format!(" <{v}>"),
            _ => String::new(),
        };
        let help = a.get_help().map(|h| h.to_string()).unwrap_or_default();
        text += &format!("{:<28}{help}\n", format!("  {short}--{long}{value}"));
    }
    text += &cmd
        .get_after_help()
        .map(|h| h.to_string())
        .unwrap_or_default();
    text += &format!(
        "{:<28}show this help\n\nExit codes: 0 ok, 1 error, 2 usage\n",
        "  -h, --help"
    );
    out(&text);
}

/// Prints the help of command `name`
pub fn print_command_help(name: &str) {
    let root = Cli::command();
    command_help(name, root.find_subcommand(name).expect("known command"));
}

/// The command help [<group> | <command>]
pub fn help(args: &[String]) -> Result<()> {
    if let Some(extra) = args.get(2) {
        return Err(usage(format!("unexpected argument '{extra}'")));
    }
    let Some(topic) = args.first() else {
        short_help();
        return Ok(());
    };
    let root = Cli::command();
    let unknown = |t: &str| usage(format!("unknown topic '{t}'"));
    let cmd = root.find_subcommand(topic).ok_or_else(|| unknown(topic))?;
    match args.get(1).filter(|a| !a.is_empty()) {
        None if cmd.has_subcommands() => group_help(cmd.get_name()),
        None => command_help(cmd.get_name(), cmd),
        Some(verb) => {
            let sub = cmd.find_subcommand(verb).ok_or_else(|| unknown(verb))?;
            command_help(&format!("{} {verb}", cmd.get_name()), sub);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn error(line: &str) -> String {
        let argv: Vec<String> = line.split(' ').map(String::from).collect();
        let mut ui = Ui::new();
        match parse(&mut ui, &argv) {
            Err(e) => format!("{}: {e}", ui.cmd_name),
            Ok(_) => "ok".into(),
        }
    }

    #[test]
    fn the_definition_is_valid() {
        Cli::command().debug_assert();
    }

    #[test]
    fn errors_have_the_texts_of_the_spec() {
        for (line, want) in [
            ("init --nope", "init: unknown option '--nope'"),
            ("install -xy", "install: unknown option '-xy'"),
            ("update -yy", "update: unknown option '-yy'"),
            ("update -y -y", "update: --yes given twice"),
            ("init --name a --name b", "init: --name given twice"),
            ("init --name", "init: --name needs a value"),
            ("init --here=1", "init: --here takes no value"),
            (
                "init --dir a --here",
                "init: --dir and --here exclude each other",
            ),
            ("cf show x", "config show: unexpected argument 'x'"),
            ("cf nope", "config: unknown command 'nope'"),
            ("nope", ": unknown command 'nope'"),
            (
                "install --install-dir=",
                "install: --install-dir needs a value",
            ),
        ] {
            assert_eq!(error(line), want, "{line}");
        }
    }

    #[test]
    fn exec_stops_at_the_command() {
        let argv: Vec<String> = ["exec", "--service", "proxy", "ls", "-x", "--", "--help"]
            .map(String::from)
            .to_vec();
        let mut ui = Ui::new();
        let Ok(Some(Cmd::Exec(a))) = parse(&mut ui, &argv) else {
            panic!("no exec")
        };
        assert_eq!(a.service.as_deref(), Some("proxy"));
        assert_eq!(a.args, ["ls", "-x", "--", "--help"]);
    }
}
