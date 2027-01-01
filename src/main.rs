//! sbxctr manages sandbox projects: a hardened agent container with a proxy. See
//! docs/port-map.md for the modules

mod age;
mod app;
mod base;
mod ca;
mod checks;
mod cli;
mod config;
mod container;
mod cred;
mod cred_install;
mod credentials;
mod definitions;
mod doctor;
mod error;
mod hosts;
mod images;
mod init;
mod install;
mod isolation;
mod keep;
mod lock;
mod mounts;
mod network;
mod pm;
mod proxy;
mod shadow;
mod shared;
mod show;
mod sys;
mod ui;
mod update;

use std::ffi::OsString;
use std::process::ExitCode;

use app::App;
use cli::{Cmd, ConfigCmd};
use error::Result;

/// `raw` holds the same arguments as `argv`, with the bytes as given
fn dispatch(app: &mut App, argv: &[String], raw: &[OsString]) -> Result<()> {
    #[cfg(feature = "test-hooks")]
    if argv.first().is_some_and(|a| a == "__check-images") {
        return images::check_command(app, &argv[1..]);
    }
    let Some(cmd) = cli::parse(&mut app.ui, argv)? else {
        return Ok(());
    };
    // the words of exec are the last arguments and stay as they are (AD-92)
    let words = match &cmd {
        Cmd::Exec(a) => a.args.len(),
        _ => 0,
    };
    let (own, words) = raw.split_at(raw.len() - words);
    if let Some(bad) = own.iter().find(|a| a.to_str().is_none()) {
        let bad = sys::quoted(&bad.to_string_lossy());
        return Err(error::usage(format!("argument {bad} is not valid UTF-8")));
    }
    match &cmd {
        Cmd::Init(a) => app.init(a),
        Cmd::Update(a) => app.update(a),
        Cmd::Shadow(a) => app.shadow(a),
        Cmd::Diff(a) => app.diff(&a.args),
        Cmd::Exec(a) => app.exec(a, words),
        Cmd::Attach(_) => app.attach(),
        Cmd::Keep(a) => app.keep(a),
        Cmd::Completion(a) => app.completion(a),
        Cmd::Install(a) => app.install(a),
        Cmd::Help(a) => cli::help(&a.args),
        Cmd::Doctor(_) => app.doctor(),
        Cmd::Dk { .. } => app.docker(),
        Cmd::Config { cmd } => match cmd {
            ConfigCmd::Show(a) => app.config_show(a),
            ConfigCmd::Path(a) => app.config_path(a),
            ConfigCmd::Gen(a) => app.config_gen(a),
            ConfigCmd::Keys(_) => app.config_keys(),
            ConfigCmd::Validate(a) => app.config_validate(a),
            ConfigCmd::Mounts(a) => app.config_mounts(a),
            ConfigCmd::Ca(a) => app.config_ca(a),
        },
        Cmd::Cred { cmd } => app.cred(cmd),
        Cmd::Pm { cmd } => app.podman(cmd),
        Cmd::Run(cmd) => app.run_runtime(cmd),
    }
}

fn main() -> ExitCode {
    sys::catch_signals();
    std::sync::LazyLock::force(&sys::START_DIR);
    let raw: Vec<OsString> = std::env::args_os().skip(1).collect();
    let argv: Vec<String> = raw
        .iter()
        .map(|a| a.to_string_lossy().into_owned())
        .collect();
    let mut app = App::new();
    let code = match dispatch(&mut app, &argv, &raw) {
        Ok(()) => 0,
        Err(e) => app.ui.finish(&e),
    };
    if code == 0 {
        // OUT-13: for the commands without an own end of their table
        app.ui.cut_hint();
    }
    app.release_lock();
    ExitCode::from(code as u8)
}
