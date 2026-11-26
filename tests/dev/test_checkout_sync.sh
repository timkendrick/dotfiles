# shellcheck shell=bash
# Tests of "dev project checkout sync", with a local endpoint in place of the project container

# Stub the cluster access of a project whose project.yaml is in the file project.yaml
setup_sync_project() {
  work_dir=""
  opt_allow=""
  opt_force=false
  opt_dry_run=false
  opt_path="$1"
  mkdir -p root
  require_project() { :; }
  project_definition() { yaml_to_json <project.yaml; }
  open_project_endpoint() { printf -v "$2" '%s' "$(local_endpoint "$PWD/root")"; }
  current_side() { echo local; }
}

# Push a new commit to the main branch of the remote
advance_remote_main() {
  commit_file seed "$1"
  git -C seed push --quiet origin HEAD:refs/heads/main 2>/dev/null
}

test_checkout_sync_clones_and_moves() {
  setup_vcs
  git clone --quiet "$remote_url" seed 2>/dev/null
  advance_remote_main a
  printf 'checkouts:\n  - {path: repo, vcs: git, url: "%s", hooks: {sync: "echo $DEV_HOOK_TRIGGER >>../hook.log"}}\n' \
    "$remote_url" >project.yaml
  setup_sync_project repo
  (cmd_checkout_sync demo "$opt_path") >/dev/null 2>&1
  assert_eq a "$(cat root/repo/a)"
  assert_eq sync "$(cat root/hook.log)" "the clone runs the sync hook"

  advance_remote_main b
  (cmd_checkout_sync demo "$opt_path") >/dev/null 2>&1
  assert_eq b "$(cat root/repo/b)" "a fast-forward moves the worktree"
  assert_eq "sync
sync" "$(cat root/hook.log)"

  (cmd_checkout_sync demo "$opt_path") >/dev/null 2>&1
  assert_eq 2 "$(wc -l <root/hook.log | tr -d ' ')" "a sync without changes runs no hook"
}

test_checkout_sync_refusals() {
  setup_vcs
  git clone --quiet "$remote_url" seed 2>/dev/null
  advance_remote_main a
  printf 'checkouts:\n  - {path: repo, vcs: git, url: "%s"}\n' "$remote_url" >project.yaml
  setup_sync_project repo
  git clone --quiet "$remote_url" root/repo 2>/dev/null
  git -C root/repo checkout --quiet -b feat
  advance_remote_main b

  local output
  output="$( (cmd_checkout_sync demo "$opt_path") 2>&1)" && fail "a move to another branch syncs without --force"
  assert_contains "$output" "override them with --force"
  assert_eq feat "$(git -C root/repo symbolic-ref --short HEAD)"

  echo x >root/repo/untracked
  output="$( (opt_force=true; cmd_checkout_sync demo "$opt_path") 2>&1)" && fail "a dirty worktree syncs"
  assert_contains "$output" "override them with --allow dirty"

  output="$( (opt_force=true; opt_dry_run=true; opt_allow=dirty; cmd_checkout_sync demo "$opt_path") 2>&1)"
  assert_contains "$output" "worktree . main $(git -C seed rev-parse HEAD)"
  assert_eq feat "$(git -C root/repo symbolic-ref --short HEAD)" "a dry run changes nothing"

  (opt_force=true; opt_allow=dirty; cmd_checkout_sync demo "$opt_path") >/dev/null 2>&1
  assert_eq main "$(git -C root/repo symbolic-ref --short HEAD)"
  assert_eq b "$(cat root/repo/b)"
}

test_checkout_sync_jj_tracks_and_moves() {
  setup_vcs
  git clone --quiet "$remote_url" seed 2>/dev/null
  advance_remote_main a
  git -C seed push --quiet origin HEAD:refs/heads/task/x 2>/dev/null
  printf 'checkouts:\n  - {path: repo, vcs: jj, url: "%s"}\n' "$remote_url" >project.yaml
  setup_sync_project repo
  (cmd_checkout_sync demo "$opt_path") >/dev/null 2>&1
  advance_remote_main b
  printf 'checkouts:\n  - {path: repo, vcs: jj, url: "%s", options: {track: ["glob:task/*"]}}\n' "$remote_url" >project.yaml
  (cmd_checkout_sync demo "$opt_path") >/dev/null 2>&1
  assert_eq "$(git -C seed rev-parse HEAD)" "$(jj -R root/repo --ignore-working-copy log --no-graph -r @- -T commit_id)"
  assert_contains "$(jj -R root/repo --ignore-working-copy bookmark list -T 'name ++ "\n"')" task/x
}

test_checkout_sync_url_mismatch() {
  setup_vcs
  git clone --quiet "$remote_url" seed 2>/dev/null
  advance_remote_main a
  printf 'checkouts:\n  - {path: repo, vcs: git, url: "%s"}\n' "$remote_url-moved" >project.yaml
  setup_sync_project repo
  git clone --quiet "$remote_url" root/repo 2>/dev/null
  local output
  output="$( (cmd_checkout_sync demo "$opt_path") 2>&1)" && fail "a sync with another URL succeeds"
  assert_contains "$output" "has no remote with the URL $remote_url-moved"
}
