# shellcheck shell=bash
# Tests of the pod script, run on local endpoints

# Print the records of a scan as "P|<path>" and "W|<checkout>|<worktree>" lines, sorted
scan_summary() {
  show_records | grep . | LC_ALL=C sort
}

test_pod_scan_state() {
  mkdir -p root/zsh root/dev/sshd root/other
  echo history >root/zsh/history
  echo key >root/dev/sshd/key
  echo other >root/other/file
  ln -s history root/zsh/link
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  assert_eq "P|dev/sshd/key
P|zsh/history
P|zsh/link" "$(endpoint_exec "$endpoint" scan-state "$PWD/root" zsh dev missing | scan_summary)"
}

test_pod_records() {
  mkdir -p root/zsh
  echo history >root/zsh/history
  ln -s history root/zsh/link
  local endpoint history_hash link_hash records
  endpoint="$(local_endpoint "$PWD/root")"
  history_hash="$(printf 'history\n' | sha256sum | cut -c1-64)"
  link_hash="$(printf 'history' | sha256sum | cut -c1-64)"
  records="$(printf 'zsh/history%szsh/link%smissing%s' "$RS" "$RS" "$RS" \
    | endpoint_exec --stdin "$endpoint" records "$PWD/root" | show_records | grep . | LC_ALL=C sort)"
  assert_eq 2 "$(grep -c . <<<"$records")"
  assert_contains "$records" "F|f|644|8|$history_hash|zsh/history"
  assert_contains "$records" "|7|$link_hash|zsh/link"
  assert_contains "$records" "F|l|"
  assert_eq "" "$(endpoint_exec --stdin "$endpoint" records "$PWD/root" </dev/null)"
}

test_pod_scan_project_skips_tracked_files() {
  setup_vcs
  mkdir -p root/notes
  git clone --quiet "$remote_url" root/repo 2>/dev/null
  commit_file root/repo tracked
  printf '.env\n' >root/repo/.gitignore
  git -C root/repo add .gitignore
  git -C root/repo commit --quiet -m ignore
  echo secret >root/repo/.env
  echo note >root/notes/a.md
  git -C root/repo worktree add --quiet --detach ../repo-wt
  echo wt >root/repo-wt/.env
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  assert_eq "P|notes/a.md
P|repo-wt/.env
P|repo/.env
W|repo|repo
W|repo|repo-wt" "$(endpoint_exec "$endpoint" scan-project "$PWD/root" repo git | scan_summary)"
}

test_pod_worktrees_outside_root() {
  setup_vcs
  mkdir root
  git clone --quiet "$remote_url" root/repo 2>/dev/null
  commit_file root/repo a
  git -C root/repo worktree add --quiet --detach ../../outside
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  local output
  output="$(endpoint_exec "$endpoint" worktrees "$PWD/root" repo git missing git | show_records)"
  assert_contains "$output" "repo|repo|inside"
  assert_contains "$output" "repo|$(cd outside && pwd -P)|outside"
  assert_not_contains "$output" missing
}

test_pod_adapter_failures_fail_the_command() {
  setup_vcs
  mkdir root adapters
  git clone --quiet "$remote_url" root/repo 2>/dev/null
  commit_file root/repo a
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\ncase "$1" in worktrees|files) exit 1 ;; esac\nexec %q "$@"\n' \
    "$ADAPTERS_PATH/git" >adapters/git
  chmod +x adapters/git
  ADAPTERS_PATH="$PWD/adapters"
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  assert_status 1 endpoint_exec "$endpoint" worktrees "$PWD/root" repo git
  assert_status 1 endpoint_exec "$endpoint" scan-project "$PWD/root" repo git
}

test_pod_read_write_delete() {
  mkdir -p left/a right
  echo one >left/a/file
  chmod 755 left/a/file
  ln -s file left/a/link
  local left right
  left="$(local_endpoint "$PWD/left")"
  right="$(local_endpoint "$PWD/right")"
  printf "a/file${RS}a/link${RS}" | endpoint_exec --stdin "$left" read "$PWD/left" \
    | endpoint_exec --stdin "$right" write "$PWD/right"
  assert_eq one "$(cat right/a/file)"
  [[ -x right/a/file ]] || fail "the mode was not kept"
  assert_eq file "$(readlink right/a/link)"
  printf "a/file${RS}" | endpoint_exec --stdin "$right" delete "$PWD/right"
  [[ ! -e right/a/file ]] || fail "the file was not deleted"
}

test_pod_run_hooks() {
  mkdir -p root/ws
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  endpoint_exec "$endpoint" run-hooks "$PWD/root" merge 'echo "project $DEV_HOOK_TRIGGER" >>log' \
    ws 'echo "ws $DEV_HOOK_TRIGGER $(basename "$PWD")" >>../log' 2>/dev/null
  assert_eq "ws merge ws
project merge" "$(cat root/log)"
  assert_status 1 endpoint_exec "$endpoint" run-hooks "$PWD/root" merge "" ws false
}

test_pod_detect_and_path_state() {
  setup_vcs
  mkdir -p root/empty root/plain
  echo x >root/plain/x
  jj git init --quiet root/both 2>/dev/null
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  assert_eq "git
jj" "$(endpoint_exec "$endpoint" detect "$PWD/root" both)"
  assert_eq "" "$(endpoint_exec "$endpoint" detect "$PWD/root" plain)"
  assert_eq missing "$(endpoint_exec "$endpoint" path-state "$PWD/root" nope)"
  assert_eq empty "$(endpoint_exec "$endpoint" path-state "$PWD/root" empty)"
  assert_eq nonempty "$(endpoint_exec "$endpoint" path-state "$PWD/root" plain)"
}

test_pod_lost_files() {
  mkdir -p home/.config/tool home/projects/grfn home/.local/state/zsh
  touch -t 202001010000 home/image-file
  touch -t 202101010000 marker
  echo new >home/new-file
  echo config >home/.config/tool/config
  ln -s new-file home/new-link
  echo note >home/projects/grfn/note
  echo history >home/.local/state/zsh/history
  local endpoint
  endpoint="$(local_endpoint "$PWD/home")"
  assert_eq "$PWD/home/.config/tool/config
$PWD/home/new-file
$PWD/home/new-link" "$(endpoint_exec "$endpoint" lost-files "$PWD/home" "$PWD/marker" \
    "$PWD/home/projects" "$PWD/home/.local/state/zsh" | LC_ALL=C sort)"
}

test_pod_clone_and_restore_pass_options() {
  setup_vcs
  git clone --quiet "$remote_url" seed 2>/dev/null
  commit_file seed a
  git -C seed push --quiet origin HEAD:refs/heads/main HEAD:refs/heads/next HEAD:refs/heads/task/a 2>/dev/null
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  endpoint_exec "$endpoint" clone "$PWD/root" repo jj "$remote_url" '{"track":["next"]}' 2>/dev/null
  assert_eq "(next)" "$(jj -R root/repo config get remotes.origin.auto-track-bookmarks)"
  printf "repo%sdev-vcs-manifest jj 1%s" "$US" "$RS" \
    | endpoint_exec --stdin "$endpoint" restore "$PWD/root" repo jj "$remote_url" '{"track":["glob:task/*"]}' >/dev/null 2>&1
  assert_eq "(glob:task/*)" "$(jj -R root/repo config get remotes.origin.auto-track-bookmarks)"
}

test_pod_ensure_checkout() {
  setup_vcs
  git clone --quiet "$remote_url" seed 2>/dev/null
  commit_file seed a
  git -C seed push --quiet origin HEAD:refs/heads/main 2>/dev/null
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  assert_eq "repo" "$(endpoint_exec "$endpoint" ensure-checkout "$PWD/root" repo git "$remote_url" '{}' 2>/dev/null | show_records)"
  assert_eq a "$(cat root/repo/a)"
  assert_eq "" "$(endpoint_exec "$endpoint" ensure-checkout "$PWD/root" repo git "$remote_url" '{}' 2>/dev/null)" \
    "an existing checkout is not cloned again"
  mkdir root/other
  echo x >root/other/file
  assert_status 1 endpoint_exec "$endpoint" ensure-checkout "$PWD/root" other git "$remote_url" '{}'
}

test_pod_remote_manifest_and_check_restore() {
  setup_vcs
  git clone --quiet "$remote_url" seed 2>/dev/null
  commit_file seed a
  git -C seed push --quiet origin HEAD:refs/heads/main 2>/dev/null
  git clone --quiet "$remote_url" root/repo 2>/dev/null
  git -C root/repo checkout --quiet -b feat
  local endpoint
  endpoint="$(local_endpoint "$PWD/root")"
  endpoint_exec "$endpoint" remote-manifest "$PWD/root" repo git "$remote_url" '{}' >records 2>/dev/null
  assert_contains "$(show_records <records)" "repo|dev-vcs-manifest git 1"
  assert_eq "repo|non-fast-forward|warn|worktree . moves from feat to main" \
    "$(endpoint_exec --stdin "$endpoint" check-restore "$PWD/root" repo git "$remote_url" missing git "$remote_url" <records 2>/dev/null | show_records)"
  assert_status 1 endpoint_exec "$endpoint" remote-manifest "$PWD/root" repo git "$remote_url" '{"branch":"nope"}'
}
