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
