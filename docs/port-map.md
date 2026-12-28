# Port map – `sbxctr.sh` to Rust

Where each of the 347 Bash functions of `sbxctr.sh` went (AD-88 in `docs/arch-decisions.md`).
Delete this file together with `sbxctr.sh`.

- Line: the first line of the function in `sbxctr.sh`
- Rust: `module::function` in `src/<module>.rs`; a crate name comes first when the crate does the main work
- Several Bash functions can map to one Rust function, and the other way round

## Layers

| Layer | Modules | Task |
|---|---|---|
| command line | `main`, `cli`, `src/help/`, `src/completion/` | parse arguments, print help, call the command |
| commands | `init`, `update`, `install`, `doctor`, `keep`, `show` | one module per command, or group of small ones |
| lifecycle | `pm`, `lock` | `up` to `down` on Podman, the project lock |
| checks | `checks` | the checks that `up` and `config validate` share |
| broker, images, compose | `broker`, `images`, `compose` | key load and state, image references and lock, compose files and invariants |
| base files | `base`, `shadow`, `mounts` | snapshot and `MANIFEST`, shadows, home mounts |
| project, config | `app`, `config` | the project folder and its settings, the TOML files |
| output, host | `ui`, `error`, `sys` | console forms and errors; processes, signals, time, paths, and files |

## Functions

| Bash function | Line | Layer | Rust |
|---|---|---|---|
| `console_mode` | 85 | output | `ui::console_mode` |
| `con_tty` | 110 | output | `ui::is_tty` |
| `con_color` | 116 | output | `ui::has_color`, `color` |
| `con_put` | 119 | output | `ui::put` |
| `con_err` | 127 | output | `ui::put_err` |
| `con_cut` | 135 | output | `ui::cell` |
| `cut_hint` | 148 | output | `ui::cut_hint` |
| `con_wrap` | 158 | output | `ui::wrap` |
| `err_line` | 199 | output | `ui::print_messages` |
| `uerr` | 204 | output | `error::usage`, `usage_hint` |
| `short_help` | 212 | command line | `cli::short_help` |
| `pm_help` | 257 | command line | `cli::group_help` |
| `config_help` | 289 | command line | `cli::group_help` |
| `cmd_info` | 328 | command line | `cli::command_help` |
| `print_cmd_help` | 464 | command line | `cli::print_command_help` |
| `parse_opts` | 488 | command line | clap (derive) in cli |
| `opt_set` | 575 | command line | clap, cli::is_given |
| `check_run_opts` | 579 | lifecycle | `pm::check_run_settings` |
| `excl` | 595 | command line | `cli::check_exclusive` |
| `group_cmds` | 610 | command line | clap (subcommands) in cli |
| `help_main` | 617 | command line | `cli::help` |
| `default_hint` | 644 | output | `ui::default_hint` |
| `hints_on` | 656 | output | `ui::hints_on` |
| `print_hint` | 684 | output | `ui::print_hint` |
| `split_message` | 692 | output | `error::fail` |
| `join_fix` | 702 | output | `error::fail_hint` |
| `split_fix` | 706 | output | `error::fail` |
| `print_messages` | 716 | output | `ui::print_messages` |
| `die` | 741 | output | `error::Error`, main::main |
| `warn` | 761 | output | `ui::warn` |
| `warn_hold` | 770 | output | `ui::warn_hold` |
| `warn_flush` | 771 | output | `ui::warn_flush` |
| `st_cols` | 799 | output | `ui::columns_for` |
| `st_need` | 815 | output | `ui::need` |
| `st_row` | 829 | output | `ui::row` |
| `st_tty` | 858 | output | `ui::is_tty` |
| `st_line` | 876 | output | `ui::line` |
| `st_print` | 890 | output | `ui::print_line` |
| `st_hint` | 905 | output | `ui::print_line_hint` |
| `st_det` | 928 | output | `ui::cell` |
| `st_text` | 935 | output | `ui::text` |
| `st_hold` | 945 | output | `ui::hold` |
| `st_split` | 949 | output | `ui::flush` |
| `st_flush` | 963 | output | `ui::flush` |
| `st_work` | 985 | output | `ui::working` |
| `st_close` | 1004 | output | `ui::close_work` |
| `st_end` | 1012 | output | `ui::end` |
| `st_abort` | 1017 | output | `ui::end_before_error` |
| `st_labels` | 1026 | output | `ui::labels` |
| `find_root_quiet` | 1036 | project | `app::find_root_quiet` |
| `find_root` | 1047 | project | `app::find_root` |
| `load_project_config` | 1054 | project | `app::load_project_config` |
| `read_name` | 1064 | project | `app::read_name` |
| `project_name` | 1079 | project | `app::project_name` |
| `suggest_name` | 1085 | project | `app::suggest_name` |
| `project_paths` | 1097 | project | `app::base_dir`, `local_dir`, `mounts_dir`, `ws_dir` |
| `load_context` | 1109 | project | `app::load_context` |
| `check_container_folder` | 1121 | project | `app::check_container_folder` |
| `sha256_of` | 1145 | host | sha2, `sys::sha`256 |
| `plain_name` | 1152 | base files | `base::plain_name` |
| `image_path` | 1159 | base files | `base::image_path` |
| `read_manifest` | 1174 | base files | `base::parse` |
| `load_manifest` | 1216 | base files | `base::manifest` |
| `base_version_text` | 1225 | base files | `base::base_version_problem` |
| `warn_base_version` | 1242 | checks | `checks::check_start_config` |
| `list_base_files` | 1252 | base files | `base::base_files` |
| `list_image_files` | 1262 | base files | `base::image_path` |
| `resolve` | 1271 | project | `app::resolve` |
| `read_shadows` | 1282 | base files | `shadow::read_shadows` |
| `write_shadows` | 1304 | base files | `shadow::write_shadows` |
| `shadow_hash` | 1317 | base files | `shadow::hash` |
| `is_stale` | 1323 | base files | `shadow::is_stale` |
| `live_shadows` | 1330 | base files | `shadow::names` |
| `untracked_overrides` | 1338 | base files | `shadow::untracked` |
| `untracked_text` | 1348 | base files | `shadow::untracked_problem` |
| `shadow_record` | 1355 | base files | `shadow::set_ancestor` |
| `set_ancestor` | 1363 | base files | `shadow::set_ancestor` |
| `make_shadow` | 1374 | base files | `shadow::make_shadow` |
| `require_base_file` | 1390 | base files | `shadow::need_base_file` |
| `one_file_operand` | 1396 | base files | `shadow::one_file` |
| `shadow_main` | 1401 | base files | `shadow::shadow` |
| `diff_main` | 1432 | base files | `shadow::diff` |
| `base_repo_problem` | 1454 | base files | `base::repo_problem` |
| `base_ref_problem` | 1469 | base files | `base::ref_problem` |
| `base_url` | 1476 | base files | `base::base_url` |
| `agent_writable` | 1489 | base files | `base::writable_problem` |
| `check_base_source` | 1501 | base files | `base::check_source` |
| `git_link` | 1514 | base files | `base::git_link` |
| `repo_git_dirs` | 1531 | base files | `base::repo_git_dirs` |
| `base_writable_problem` | 1554 | base files | `base::writable_problem` |
| `load_base_source` | 1566 | base files | `base::base_source` |
| `cleanup_fetch` | 1573 | base files | `base::TempFolder` (Drop) |
| `fetch_git` | 1585 | base files | `base::git` |
| `fetch_hint` | 1590 | base files | `base::hint` |
| `git_tail` | 1599 | base files | `base::git_tail` |
| `fetch_failed` | 1606 | base files | `base::failed` |
| `resolve_base_ref` | 1618 | base files | `base::resolve` |
| `fetch_commit` | 1655 | base files | `base::commit` |
| `copy_base_files` | 1683 | base files | `base::copy` |
| `fetch_base` | 1707 | base files | `base::fetch` |
| `write_manifest` | 1738 | base files | `base::Manifest::text` |
| `swap_base` | 1752 | base files | `base::install` |
| `list_candidates` | 1774 | base files | `mounts::mount_candidates` |
| `match_entry` | 1798 | base files | `mounts::entry` |
| `parse_mounts_file` | 1810 | base files | `mounts::parse` |
| `entries_from_candidates` | 1832 | base files | `mounts::merge_mounts` |
| `mount_problem` | 1838 | base files | `mounts::problems` |
| `check_relative` | 1841 | base files | `mounts::relative` |
| `check_source` | 1852 | base files | `mounts::source_problem` |
| `check_unique` | 1869 | base files | `mounts::unique` |
| `validate_entries` | 1886 | base files | `mounts::problems` |
| `report_problems` | 1905 | base files | `mounts::report_problems` |
| `check_mounts_file` | 1913 | base files | `mounts::check_mounts` |
| `mount_line` | 1919 | base files | `mounts::mount_line` |
| `backup_file` | 1925 | commands | `show::backup` |
| `warn_broker_mounts` | 1939 | base files | `mounts::warn_broker_mounts` |
| `problem` | 1959 | output | `ui::problem` |
| `check_warn` | 1969 | output | `ui::check_warn` |
| `check_working_dir` | 1978 | checks | `checks::check_working_dir` |
| `check_working_dir_host` | 1990 | checks | `checks::check_working_dir_host` |
| `stale_mode` | 1996 | checks | `checks::stale_mode` |
| `relative_worktrees_mode` | 2006 | checks | `checks::check_relative_worktrees` |
| `git_author_mode` | 2017 | checks | `checks::check_choices` |
| `check_name_key` | 2028 | project | `app::project_name` |
| `check_keys` | 2037 | checks | `checks::check_keys` |
| `check_shadow_files` | 2058 | checks | `checks::check_shadow_files` |
| `check_stale` | 2085 | checks | `checks::check_stale` |
| `st_stale` | 2113 | base files | `shadow::stale_line` |
| `repos_without_relpaths` | 2120 | checks | `checks::repos_without_relpaths` |
| `warn_relative_worktrees` | 2132 | checks | `checks::validate_project` |
| `set_relative_worktrees` | 2144 | lifecycle | `pm::set_relative_worktrees` |
| `load_git_identity` | 2177 | checks | `checks::git_identity` |
| `warn_git_identity` | 2197 | checks | `checks::check_start_config` |
| `unset_agent_identity` | 2206 | lifecycle | `pm::set_git_identity` |
| `set_git_identity` | 2217 | lifecycle | `pm::set_git_identity` |
| `check_mounts` | 2242 | base files | `mounts::check_mounts` |
| `compose_config` | 2262 | compose | `compose::config` |
| `config_error` | 2269 | compose | `compose::config_error` |
| `check_invariants` | 2282 | compose | serde_json, `compose::check_invariants`, `broken_invariants` |
| `up_invariants` | 2327 | compose | `compose::up_invariants` |
| `edited_fix` | 2351 | checks | `checks::edited_fix` |
| `validate_project` | 2360 | checks | `checks::validate_project` |
| `show_line` | 2431 | commands | `show::config_show` |
| `set_diff_color` | 2441 | output | `ui::has_color` |
| `run_diff` | 2447 | commands | similar, `show::show_diff` |
| `is_covered` | 2462 | host | `sys::within` |
| `merge_mounts` | 2472 | base files | `mounts::merge_mounts` |
| `enable_line` | 2534 | base files | `mounts::enable` |
| `enable_nested` | 2544 | base files | `mounts::enable_nested` |
| `show_diff` | 2566 | commands | `show::show_diff` |
| `cf_mounts` | 2574 | base files | `mounts::config_mounts` |
| `cf_path` | 2614 | commands | `show::config_path` |
| `file_value` | 2634 | config | `config::parse` |
| `clean_slashes` | 2646 | host | `sys::clean_slashes` |
| `expand_home` | 2653 | host | `sys::expand_home` |
| `show_base_files` | 2662 | commands | `show::show_base_files` |
| `cf_show` | 2687 | commands | `show::config_show` |
| `cf_keys` | 2749 | commands | `show::config_keys` |
| `gen_name` | 2773 | commands | `show::gen_name` |
| `cf_gen` | 2778 | commands | `show::config_gen` |
| `check_start_config` | 2827 | checks | `checks::check_start_config` |
| `cf_validate` | 2843 | checks | `checks::config_validate` |
| `cf_main` | 2884 | command line | `main::dispatch` |
| `machine_socket` | 2907 | compose | `compose::machine_socket` |
| `export_broker_env` | 2920 | compose | `compose::compose_env` |
| `compose_names` | 2929 | compose | `compose::file_names` |
| `missing_compose_file` | 2936 | compose | `compose::missing_compose_file` |
| `compose_env` | 2947 | compose | `compose::compose_env` |
| `export_podman_host` | 2966 | compose | `compose::podman_host` |
| `export_compose_env` | 2977 | compose | `compose::export_compose_env` |
| `key_default` | 3009 | config | `config::default_value` |
| `read_lock` | 3025 | images | `images::parse` |
| `bad_image_key` | 3044 | images | `images::bad_image_key` |
| `default_reference` | 3053 | images | `images::default_reference` |
| `dockerfile_missing` | 3077 | images | `images::dockerfile_missing` |
| `build_version` | 3083 | images | `images::build_version` |
| `build_folder` | 3093 | images | `images::build_folder` |
| `moving_policy` | 3110 | images | `images::moving_policy` |
| `resolve_images` | 3119 | images | `images::resolve_images` |
| `write_override` | 3203 | compose | `compose::write_override` |
| `override_failed` | 3245 | compose | `compose::write_override` |
| `remove_override` | 3252 | command line | `tempfile::TempDir` (Drop) |
| `build_services` | 3260 | images | `images::build_services` |
| `compose_image` | 3276 | compose | `compose::compose_image` |
| `short_digest` | 3284 | images | `images::short_digest` |
| `image_repo` | 3290 | images | `images::image_repo` |
| `read_runtime` | 3315 | images | `images::runtime` |
| `podman_version` | 3323 | images | `images::podman_version` |
| `export_check_engine` | 3337 | images | `images::check_engine` |
| `image_digests` | 3353 | images | `images::image_digests` |
| `image_date` | 3388 | images | `images::image_date` |
| `unlocked_reason` | 3397 | images | `images::unlocked_reason` |
| `check_images` | 3412 | images | `images::check_images` |
| `keeps_record` | 3455 | images | `images::kept` |
| `write_lock` | 3461 | images | `images::write_lock` |
| `broker_is_on` | 3484 | broker | `broker::broker_is_on` |
| `broker_off` | 3495 | lifecycle | `pm::broker_off` |
| `parse_perms` | 3500 | broker | `broker::parse_perms` |
| `in_range` | 3521 | broker | `broker::in_range` |
| `br_problem` | 3532 | broker | `broker::check_settings` |
| `br_try` | 3536 | broker | `broker::check_settings` |
| `load_proxy_settings` | 3545 | broker | `broker::check_settings` |
| `load_broker_settings` | 3558 | broker | `broker::broker_settings` |
| `broker_placeholders` | 3617 | broker | `broker::Settings` (default) |
| `broker_preflight` | 3624 | broker | `broker::broker_preflight` |
| `check_settings` | 3657 | broker | `broker::check_settings` |
| `lock_hint` | 3689 | lifecycle | `lock::hint` |
| `pid_alive` | 3698 | lifecycle | rustix, `lock::alive` |
| `recover_lock` | 3717 | lifecycle | `lock::recover` |
| `release_lock` | 3758 | lifecycle | `lock::release_lock` |
| `on_exit` | 3770 | command line | `main::main` |
| `lock_traps` | 3778 | host | signal-hook, `sys::catch_signals` |
| `acquire_lock` | 3784 | lifecycle | `lock::acquire_lock` |
| `broker_state` | 3812 | broker | `broker::broker_state` |
| `broker_wait_failed` | 3839 | broker | `broker::not_running` |
| `wait_broker` | 3846 | broker | `broker::wait_broker` |
| `wait_proxy` | 3866 | lifecycle | `pm::wait_proxy` |
| `proxy_up` | 3881 | lifecycle | `pm::proxy_up` |
| `proxy_start` | 3887 | lifecycle | `pm::proxy_start` |
| `key_pid_running` | 3898 | broker | `broker::poll` |
| `term_key_transfer` | 3907 | broker | `broker::terminate` |
| `end_key_transfer` | 3918 | broker | `broker::end` |
| `key_load_interrupted` | 3950 | broker | `broker::end` |
| `load_broker_key` | 3965 | broker | `broker::load_broker_key` |
| `load_key_and_serve` | 3990 | broker | `broker::load_key_and_serve` |
| `settle_broker` | 3998 | broker | `broker::settle_broker` |
| `warn_no_runtime_limit` | 4013 | broker | `broker::warn_no_runtime_limit` |
| `warn_reused_broker` | 4020 | broker | `broker::warn_reused_broker` |
| `broker_up` | 4031 | broker | `broker::broker_up` |
| `broker_start` | 4046 | broker | `broker::broker_start` |
| `broker_restart` | 4066 | broker | `broker::broker_restart` |
| `remove_renamed_containers` | 4077 | lifecycle | `pm::remove_renamed_containers` |
| `broker_check` | 4095 | broker | `broker::broker_check` |
| `proxy_restart` | 4112 | lifecycle | `pm::proxy_restart` |
| `run_acceptance` | 4125 | lifecycle | `pm::run_acceptance` |
| `check_agent_git` | 4141 | lifecycle | `pm::check_agent_git` |
| `pm_exec` | 4156 | commands | `keep::exec` |
| `pm_main` | 4284 | lifecycle | `pm::podman` |
| `is_section` | 4365 | config | `config::KEYS` |
| `key_sections` | 4375 | config | `config::KEYS` |
| `key_env` | 4387 | config | `config::env_name` |
| `env_value` | 4399 | config | `config::env_value` |
| `user_config_path` | 4408 | config | `config::user_config_path` |
| `parse_value` | 4414 | config | toml_edit, `config::value` |
| `conf_warn` | 4482 | config | `config::warn` |
| `conf_unknown` | 4487 | config | `config::parse` |
| `conf_unreadable` | 4504 | config | `config::hints_of` |
| `conf_flush` | 4514 | project | `app::load_file` |
| `parse_config_file` | 4530 | config | toml_edit, `config::parse` |
| `load_config` | 4643 | project | `app::load_config` |
| `setting` | 4657 | project | `app::setting` |
| `conf_body` | 4681 | config | `config::body` |
| `user_template` | 4703 | config | `config::user_template` |
| `project_template` | 4711 | config | `config::project_template` |
| `ask` | 4721 | output | rustyline, `ui::ask` |
| `init_fail` | 4726 | commands | `init::init_fail` |
| `init_stop` | 4735 | commands | `init::init` |
| `init_try` | 4744 | commands | `init::init_item` |
| `sh_word` | 4753 | host | `sys::sh_word` |
| `init_put` | 4756 | commands | `init::init_item` |
| `repo_basename` | 4764 | commands | `init::repo_basename` |
| `init_repo_dir` | 4780 | commands | `init::set_repo` |
| `init_derive_name` | 4789 | commands | `init::derive_name` |
| `init_check_name` | 4798 | commands | `init::check_name` |
| `init_check_new_dir` | 4812 | commands | `init::check_new_dir` |
| `init_ask_name` | 4822 | commands | `init::edit_name` |
| `init_target` | 4836 | commands | `init::init_target` |
| `init_check_dir` | 4869 | commands | `init::check_items` |
| `init_base_source` | 4879 | commands | `init::init_base` |
| `toml_string` | 4900 | config | toml_writer, `config::toml_string` |
| `init_toml` | 4914 | config | `config::project_template` |
| `init_fetch` | 4929 | commands | `init::init_fetch` |
| `init_lock` | 4971 | commands | `init::init_lock` |
| `init_clone` | 4997 | commands | `init::init_clone` |
| `portable_repo` | 5023 | commands | `init::portable_repo` |
| `init_next_steps` | 5031 | commands | `init::next_steps` |
| `init_main` | 5052 | commands | `init::init` |
| `split_list` | 5169 | commands | `install::split_list` |
| `alias_list` | 5183 | commands | `install::alias_list` |
| `aliases_from_opt` | 5208 | commands | `install::alias_list` |
| `aliases_from_setting` | 5212 | commands | `install::alias_list` |
| `set_names` | 5217 | commands | `install::names` |
| `emit_common` | 5225 | command line | `src/completion/common.sh` |
| `_sbxctr_opt` | 5227 | command line | `src/completion/` (shell code) |
| `_sbxctr_root` | 5235 | command line | `src/completion/` (shell code) |
| `_sbxctr_base_files` | 5243 | command line | `src/completion/` (shell code) |
| `_sbxctr_shadowed` | 5254 | command line | `src/completion/` (shell code) |
| `_sbxctr_pick` | 5263 | command line | `src/completion/` (shell code) |
| `emit_bash` | 5405 | commands | `install::bash_script`, `src/completion/bash_*.sh` |
| `_sbxctr_line_words` | 5409 | command line | `src/completion/` (shell code) |
| `_sbxctr_candidates` | 5428 | command line | `src/completion/` (shell code) |
| `_sbxctr` | 5437 | command line | `src/completion/` (shell code) |
| `emit_zsh_defs` | 5456 | command line | `src/completion/zsh_defs.zsh` |
| `_sbxctr_candidates` | 5459 | command line | `src/completion/` (shell code) |
| `_sbxctr` | 5468 | command line | `src/completion/` (shell code) |
| `emit_zsh_eval` | 5480 | commands | `install::zsh_script` |
| `emit_zsh_file` | 5488 | commands | `install::zsh_file` |
| `plan_add` | 5500 | commands | `install::Target` |
| `check_tagged` | 5507 | commands | `install::check_tagged` |
| `plan_completion` | 5513 | commands | `install::completion_targets` |
| `run_plan` | 5532 | commands | `install::run_plan` |
| `doctor_check` | 5586 | commands | `doctor::check_failed` |
| `install_fix` | 5593 | commands | `doctor::install_fix` |
| `version_ge` | 5596 | host | `sys::version_ge` |
| `tool_version` | 5610 | host | `sys::tool_version` |
| `doctor_git` | 5622 | commands | `doctor::check_git` |
| `doctor_tool` | 5636 | commands | `doctor::check_tool`, `check_optional` |
| `doctor_gnu_timeout` | 5660 | commands | `doctor::check_timeout` |
| `swap_info` | 5678 | commands | `doctor::swap_info` |
| `doctor_main` | 5728 | commands | `doctor::doctor` |
| `run_runtime` | 5786 | lifecycle | `pm::run_runtime` |
| `dk_main` | 5797 | lifecycle | `pm::docker` |
| `install_main` | 5809 | commands | `install::install` |
| `exec_main` | 5861 | commands | `keep::exec` |
| `keep_clean` | 5892 | commands | `keep::keep_clean` |
| `keep_normalize` | 5908 | host | `sys::normalize` |
| `keep_path` | 5918 | commands | `keep::container_path` |
| `keep_image_path` | 5950 | commands | `keep::is_image_path` |
| `keep_check_unique` | 5955 | commands | `keep::check_unique` |
| `keep_check_container` | 5969 | commands | `keep::keep_running` |
| `keep_check_tmp` | 5994 | commands | `keep::keep` |
| `keep_escape` | 6005 | commands | `keep::escape` |
| `keep_folder` | 6013 | commands | `keep::keep_folder` |
| `keep_copy` | 6028 | commands | `keep::copy` |
| `keep_blocker` | 6050 | commands | `keep::blocker` |
| `keep_next_steps` | 6064 | commands | `keep::keep_next_steps` |
| `keep_main` | 6103 | commands | `keep::keep` |
| `check_new_build_folders` | 6155 | commands | `update::check_new_build_folders` |
| `rebuild_warning` | 6181 | commands | `update::rebuild_warning` |
| `update_opts` | 6188 | command line | `cli::UpdateArgs` |
| `update_rebuild_checks` | 6197 | commands | `update::update_rebuild_checks` |
| `update_old_base` | 6228 | commands | `update::update_old_base` |
| `update_compare` | 6263 | commands | `update::compare` |
| `update_stale` | 6290 | commands | `update::update_apply` |
| `update_report_base` | 6303 | commands | `update::report_base` |
| `update_report_behind` | 6332 | commands | `update::report_behind` |
| `image_label` | 6356 | commands | `update::image_label` |
| `image_runs` | 6368 | commands | `update::image_runs` |
| `update_report_images` | 6373 | commands | `update::report_images` |
| `update_agent_tag` | 6425 | commands | `update::agent_tag_changes` |
| `update_effect` | 6441 | commands | `update::report_effect` |
| `update_apply` | 6467 | commands | `update::update_apply` |
| `update_rebuild` | 6489 | commands | `update::update_rebuild` |
| `update_main` | 6514 | commands | `update::update` |
| `completion_main` | 6598 | commands | `install::completion` |
| `use_gnu_tools` | 6627 | host | `sys::gnu_path` |
| `main` | 6643 | command line | `main::main`, `dispatch` |
