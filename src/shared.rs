//! The proxy that all projects of the host user share (AD-103), and the key mode
//! that chooses between it and a proxy of the project's own

use crate::app::{App, file_value};
use crate::config::{KEYS, user_config_path};
use crate::error::Result;
use crate::sys;
use crate::ui::Message;

const DEDICATED: &str = "dedicated";

impl App {
    /// Whether the project uses the shared proxy
    pub fn is_shared(&self) -> bool {
        self.setting("proxy", "mode") != DEDICATED
    }

    /// The settings of the shared proxy come from the user file only: else the
    /// projects would change it in turns, and one could open it for all
    pub fn check_mode(&mut self) -> Result<()> {
        let mode = self.setting("proxy", "mode");
        if mode == DEDICATED {
            return Ok(());
        }
        if mode != "shared" {
            return self.ui.problem(
                format!("[proxy] mode is '{mode}'"),
                "use \"shared\" or \"dedicated\"",
            );
        }
        let (project, user) = (self.project_file(), user_config_path());
        let own = format!("set mode = \"dedicated\" in [proxy] of {project}");
        let mut all: Vec<Message> = Vec::new();
        for k in KEYS {
            if k.section != "proxy" || k.name == "mode" {
                continue;
            }
            let id = format!("proxy.{}", k.name);
            if let Some(var) = k.env_name().filter(|v| sys::env(v).is_some()) {
                all.push((
                    format!("{var} cannot change the shared proxy"),
                    format!("unset it, or {own}"),
                ));
            }
            let broken = |(f, i): &(String, String)| *f == project && *i == id;
            if file_value(&self.project, &id).is_some() || self.broken.iter().any(broken) {
                let other = match k.name {
                    "build" => "use an image".into(),
                    _ => format!("move {} to {user}", k.name),
                };
                all.push((
                    format!(
                        "{} in [proxy] of {project} cannot change the shared proxy",
                        k.name
                    ),
                    format!("{own}, or {other}"),
                ));
            } else if k.name == "build" && file_value(&self.user, &id).is_some() {
                all.push((
                    format!("build in [proxy] of {user} is not possible for the shared proxy"),
                    format!("remove it, or {own}"),
                ));
            }
        }
        self.ui.problems(&all)
    }
}
