//! Compose through `docker compose`: there is no Compose library for Rust.

use std::path::Path;
use std::process::{Command, Stdio};

use serde_json::{Map, Value};

use crate::spec::Runtime;
use crate::{At, Res};

/// Runs `docker compose` and returns its stdout; stderr goes to the user.
fn compose(
    file: &Path,
    name: Option<&str>,
    runtime: Option<Runtime>,
    args: &[&str],
) -> Res<String> {
    let object = file.display().to_string();
    let step = format!("compose {}", args[0]);
    let mut command = Command::new("docker");
    command.args(["compose", "--file"]).arg(file);
    // Without a name, Compose takes the one in the file
    if let Some(name) = name {
        command.args(["--project-name", name]);
    }
    command.args(args);
    if let Some(runtime) = runtime {
        command.env("SBXPROTO_RUNTIME", runtime.as_str());
    }
    let output = command
        .stderr(Stdio::inherit())
        .output()
        .at(&step, &object)?;
    if !output.status.success() {
        return Err(format!("{step} {object}: {}", output.status));
    }
    String::from_utf8(output.stdout).at(&step, &object)
}

pub fn up(file: &Path, name: Option<&str>, runtime: Option<Runtime>) -> Res<Map<String, Value>> {
    let args = ["up", "--detach", "--wait", "--wait-timeout", "90"];
    compose(file, name, runtime, &args)?;
    services(file, name)
}

pub fn down(file: &Path, name: Option<&str>) -> Res<Map<String, Value>> {
    compose(file, name, None, &["down", "--volumes"])?;
    services(file, name)
}

fn services(file: &Path, name: Option<&str>) -> Res<Map<String, Value>> {
    let config = compose(file, name, None, &["config", "--format", "json"])?;
    let ps = compose(file, name, None, &["ps", "--all", "--format", "json"])?;
    states(&config, &ps).at("read services of", &file.display().to_string())
}

/// State of each service in `config`; `ps` has one JSON object per line.
fn states(config: &str, ps: &str) -> serde_json::Result<Map<String, Value>> {
    let config: Value = serde_json::from_str(config)?;
    let mut states: Map<String, Value> = config["services"]
        .as_object()
        .into_iter()
        .flat_map(|services| services.keys())
        .map(|name| (name.clone(), "absent".into()))
        .collect();
    for line in ps.lines().filter(|l| !l.is_empty()) {
        let container: Value = serde_json::from_str(line)?;
        if let Some(name) = container["Service"].as_str() {
            states.insert(name.into(), container["State"].clone());
        }
    }
    Ok(states)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn states_of_all_services() {
        let config = r#"{"name":"p","services":{"a":{},"b":{}}}"#;
        let ps = "{\"Service\":\"a\",\"State\":\"running\"}\n\n";
        let states = states(config, ps).unwrap();
        assert_eq!(
            Value::Object(states),
            serde_json::json!({"a": "running", "b": "absent"})
        );
    }

    #[test]
    fn rejects_bad_output() {
        assert!(states("{}", "no json").is_err());
    }
}
