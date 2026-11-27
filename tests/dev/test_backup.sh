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
  assert_eq 5 "$(jq --raw-output '.formatVersion' extracted/manifest.json)"
  assert_eq a "$(cat extracted/files/notes/a.md)"
  assert_eq shada "$(cat extracted/state/nvim/shada/main.shada)"
  assert_eq false "$([[ -e extracted/state/nvim/log ]] && echo true || echo false)"

  project_exists() { return 1; }
  check_project_target() { :; }
  cmd_project_backup_restore demo backup.tar.gz >/dev/null 2>&1
  assert_eq a "$(cat target/notes/a.md)"
  assert_eq shada "$(cat target-state/nvim/shada/main.shada)"
}
