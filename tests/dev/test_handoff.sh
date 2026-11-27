# shellcheck shell=bash
# Tests of the handoff checks, with local endpoints in place of the project containers

test_handoff_target_checks_use_restore_checks() {
  setup_vcs
  git clone --quiet "$remote_url" seed 2>/dev/null
  advance_remote_main a
  git clone --quiet "$remote_url" source 2>/dev/null
  advance_remote_main b
  git -C source pull --quiet 2>/dev/null
  mkdir root
  git clone --quiet "$remote_url" root/repo 2>/dev/null
  git -C root/repo checkout --quiet -b side HEAD~1
  commit_file root/repo unpushed
  git -C root/repo checkout --quiet main

  work_dir="$PWD/work"
  mkdir "$work_dir"
  opt_allow=""
  init_refusals
  source_definition="$(printf '{"checkouts":[{"path":"repo","vcs":"git","url":"%s"}]}' "$remote_url")"
  printf 'repo%s%s%s' "$US" "$(adapter git manifest source "$remote_url")" "$RS" >"$work_dir/manifests"
  project_exists() { :; }
  project_definition() { printf '%s' "$source_definition"; }
  project_volume_size() { echo 1Gi; }
  open_stopped_project_endpoint() { printf -v "$2" '%s' "$(local_endpoint "$PWD/root")"; }

  local output
  output="$(check_project_target demo 2>&1)"
  assert_eq "" "$(cat "$refusals_file")" "unpushed commits on a branch that the restore keeps do not refuse"
  assert_not_contains "$output" unpushed

  git -C root/repo checkout --quiet side
  echo x >root/repo/untracked
  output="$(check_project_target demo 2>&1)"
  assert_contains "$output" "non-fast-forward"
  assert_contains "$(show_records <"$refusals_file")" "target-loss|target: repo: dirty: 1 changed or untracked files in worktree .|allowable"
  assert_not_contains "$(show_records <"$refusals_file")" "non-fast-forward"
}

# Stub the cluster access of write_project_target. The target files are in target/, and the project
# state directories of an endpoint with root <dir> are in <dir>-state/.
# shellcheck disable=SC2034,SC2329
setup_project_target() {
  work_dir="$PWD/work"
  mkdir -p "$work_dir" target target-state
  : >"$work_dir/manifests"
  source_document=$'project:\n  checkouts: []\nfiles:\n  - pattern: notes/**\n    strategy: left\nstate:\n  - name: nvim\n    files:\n      - pattern: shada/**\n        strategy: left\n      - pattern: log\n        strategy: exclude\n'
  source_files="$(document_files_lines "$source_document")"
  source_state="$(document_state_json "$source_document")"
  source_definition="$(document_definition "$source_document")"
  source_secret='{}'
  source_ssh_identity='{}'
  source_ssh_authorized_keys='{}'
  source_size=1Gi
  current_side() { echo ctx/ns; }
  write_project_config() { :; }
  write_project_secret() { :; }
  write_secret_data() { :; }
  project_volume_size() { echo 1Gi; }
  regenerate_project_deployment() { :; }
  open_stopped_project_endpoint() { printf -v "$2" '%s' "$(local_endpoint "$PWD/target")"; }
  restore_checkouts() { : >"$4"; }
  run_sync_hooks() { :; }
  project_state_endpoint() { local_endpoint "$(endpoint_root "$1")-state"; }
}

test_handoff_copies_project_state() {
  setup_project_target
  write_file source/notes/a.md a
  write_file source-state/nvim/shada/main.shada shada
  write_file source-state/nvim/log log
  write_file target-state/nvim/shada/old old
  local output
  output="$(write_project_target demo "$(local_endpoint "$PWD/source")" "$(local_endpoint "$PWD/source-state")" handoff 2>/dev/null)"
  assert_contains "$output" "Files:"
  assert_contains "$output" "State:
  nvim/shada/main.shada                        left                 write to right
  nvim/shada/old                               left                 delete on right"
  assert_contains "$output" $'Total:\n  3 files to sync'
  assert_eq a "$(cat target/notes/a.md)"
  assert_eq shada "$(cat target-state/nvim/shada/main.shada)"
  assert_eq false "$([[ -e target-state/nvim/shada/old ]] && echo true || echo false)"
  assert_eq false "$([[ -e target-state/nvim/log ]] && echo true || echo false)"
}
