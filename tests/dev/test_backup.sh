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
