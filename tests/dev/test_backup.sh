# shellcheck shell=bash
# Tests of the project backup checks

test_backup_restore_name_refusal() {
  work_dir=""
  opt_allow=""
  init_refusals
  check_restore_name grfn grfn
  assert_eq "" "$(show_records <"$refusals_file")"
  check_restore_name grfn2 grfn
  assert_contains "$(show_records <"$refusals_file")" "rename|the backup is of project grfn: grfn2 shares its SSH identity"
}

test_backup_restore_name_allowed() {
  work_dir=""
  opt_allow="rename"
  init_refusals
  check_restore_name grfn2 grfn 2>/dev/null
  assert_eq "" "$(show_records <"$refusals_file")"
}

# shellcheck disable=SC2034,SC2329
test_backup_project_state_round_trip() {
  setup_project_target
  opt_allow=""
  opt_overwrite=false
  opt_yes=true
  namespace=ns
  source_ssh_identity='{"id": "key", "id.pub": "public key"}'
  write_file source/notes/a.md a
  write_file source-state/nvim/shada/main.shada shada
  write_file source-state/nvim/log log
  resolve_context() { echo ctx; }
  read_project_source() { source_endpoint="$(local_endpoint "$PWD/source")"; }
  record_source_manifests() { :; }
  cmd_project_backup_create demo backup.tar.gz >/dev/null 2>&1
  mkdir extracted
  tar --extract --gzip --file backup.tar.gz --directory extracted
  assert_eq 6 "$(jq --raw-output '.formatVersion' extracted/manifest.json)"
  assert_eq a "$(cat extracted/files/notes/a.md)"
  assert_eq shada "$(cat extracted/state/nvim/shada/main.shada)"
  assert_eq false "$([[ -e extracted/state/nvim/log ]] && echo true || echo false)"

  project_exists() { return 1; }
  check_project_target() { :; }
  cmd_project_backup_restore demo backup.tar.gz >/dev/null 2>&1
  assert_eq a "$(cat target/notes/a.md)"
  assert_eq shada "$(cat target-state/nvim/shada/main.shada)"
}

# shellcheck disable=SC2034,SC2329
test_backup_namespace_state_round_trip() {
  work_dir=""
  opt_overwrite=false
  opt_force=false
  opt_yes=true
  namespace=ns
  settings_json='{}'
  state_config zsh/history=left 'node/**=left' 'dev/**=exclude' 'aws/**=exclude'
  write_file source/zsh/history source-history
  write_file source/zsh/other source-other
  write_file source/dev/sshd/key source-key
  write_file source/aws/sso/cache/token source-token
  resolve_context() { echo ctx; }
  resource_exists() { [[ "$1" == persistentvolumeclaim ]]; }
  open_state_endpoint() { printf -v "$1" '%s' "$(local_endpoint "$state_root")"; }
  local state_root="$PWD/source"
  cmd_namespace_backup_create backup.tar.gz >/dev/null 2>&1
  mkdir extracted
  tar --extract --gzip --file backup.tar.gz --directory extracted
  assert_eq source-history "$(cat extracted/state/zsh/history)"
  [[ ! -e extracted/state/zsh/other ]] || fail "the backup has an unmatched file"
  [[ ! -e extracted/state/dev ]] || fail "the backup has excluded files of dev"
  [[ ! -e extracted/state/aws ]] || fail "the backup has excluded files of aws"

  write_file target/zsh/history target-history
  write_file target/zsh/other target-other
  write_file target/node/repl_history target-repl-history
  write_file target/dev/sshd/key target-key
  write_file target/aws/sso/cache/token target-token
  running_projects() { :; }
  kube() { :; }
  save_settings() { :; }
  regenerate_all_project_deployments() { :; }
  state_root="$PWD/target"
  work_dir=""
  cmd_namespace_backup_restore backup.tar.gz >/dev/null 2>&1
  assert_eq source-history "$(cat target/zsh/history)"
  assert_eq target-other "$(cat target/zsh/other)"
  [[ ! -e target/node/repl_history ]] || fail "the restore kept a matched file that the backup does not have"
  assert_eq target-key "$(cat target/dev/sshd/key)"
  assert_eq target-token "$(cat target/aws/sso/cache/token)"
}
