//! sbxctr manages sandbox projects: a hardened agent container with a proxy and
//! an optional GitHub token broker. See docs/port-map.md for the modules

mod app;
mod base;
mod broker;
mod checks;
mod cli;
mod compose;
mod config;
mod doctor;
mod error;
mod images;
mod init;
mod install;
mod keep;
mod lock;
mod mounts;
mod pm;
mod shadow;
mod show;
mod sys;
mod ui;
mod update;

use std::process::ExitCode;

use app::App;
use cli::{Cmd, ConfigCmd};
use error::Result;

fn dispatch(app: &mut App, argv: &[String]) -> Result<()> {
    #[cfg(feature = "test-hooks")]
    if argv.first().is_some_and(|a| a == "__check-images") {
        return images::check_command(app, &argv[1..]);
    }
    let Some(cmd) = cli::parse(&mut app.ui, argv)? else {
        return Ok(());
    };
    match &cmd {
        Cmd::Init(a) => app.init(a),
        Cmd::Update(a) => app.update(a),
        Cmd::Shadow(a) => app.shadow(a),
        Cmd::Diff(a) => app.diff(&a.args),
        Cmd::Exec(a) => app.exec(a),
        Cmd::Keep(a) => app.keep(a),
        Cmd::Completion(a) => app.completion(a),
        Cmd::Install(a) => app.install(a),
        Cmd::Help(a) => cli::help(&app.ui, &a.args),
        Cmd::Doctor(_) => app.doctor(),
        Cmd::Dk { .. } => app.docker(),
        Cmd::Config { cmd } => match cmd {
            ConfigCmd::Show(a) => app.config_show(a),
            ConfigCmd::Path(a) => app.config_path(a),
            ConfigCmd::Gen(a) => app.config_gen(a),
            ConfigCmd::Keys(_) => app.config_keys(),
            ConfigCmd::Validate(a) => app.config_validate(a),
            ConfigCmd::Mounts(a) => app.config_mounts(a),
        },
        Cmd::Pm { cmd } => app.podman(cmd),
        Cmd::Run(cmd) => app.run_runtime(cmd),
    }
}

fn main() -> ExitCode {
    sys::catch_signals();
    let argv: Vec<String> = std::env::args_os()
        .skip(1)
        .map(|a| a.to_string_lossy().into_owned())
        .collect();
    let mut app = App::new();
    let code = match dispatch(&mut app, &argv) {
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
