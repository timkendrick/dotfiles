# shellcheck shell=bash
# Tests of checkouts at the project root (path ".")

# Push a commit with the files a and sub/b to the remote
seed_remote() {
  git clone --quiet "$remote_url" seed 2>/dev/null
  mkdir -p seed/sub
  echo a >seed/a
  echo b >seed/sub/b
  git -C seed add a sub/b
  git -C seed commit --quiet -m seed
  git -C seed push --quiet origin main
}

# Create a project root with an untracked tool directory
make_project_root() {
  mkdir -p root/.pnpm-store
  echo store >root/.pnpm-store/x
  root_endpoint="$(local_endpoint "$PWD/root")"
}

test_root_clone_git_into_non_empty_root() {
  setup_vcs
  seed_remote
  make_project_root
  endpoint_exec "$root_endpoint" clone "$PWD/root" . git "$remote_url" '{}' 2>/dev/null
  assert_eq a "$(cat root/a)"
  assert_eq store "$(cat root/.pnpm-store/x)"
  assert_eq "$(cd root && pwd -P)" "$(git -C root rev-parse --show-toplevel)"
  assert_eq "" "$(ls -d root/.dev-clone-* 2>/dev/null)" "the temporary clone remains"
}

test_root_clone_jj_into_non_empty_root() {
  setup_vcs
  seed_remote
  make_project_root
  echo '/.pnpm-store/' >exclude
  endpoint_exec "$root_endpoint" clone "$PWD/root" . jj "$remote_url" '{}' 2>/dev/null
  cat exclude >>root/.git/info/exclude
  assert_eq a "$(cat root/a)"
  assert_status 0 adapter jj detect root
  assert_eq "" "$(adapter jj check root "$remote_url")" "the clone is not clean"
}

test_root_clone_refuses_clashes() {
  setup_vcs
  seed_remote
  make_project_root
  echo mine >root/a
  assert_status 1 endpoint_exec "$root_endpoint" clone "$PWD/root" . git "$remote_url" '{}'
  assert_eq mine "$(cat root/a)"
  assert_eq "" "$(ls -A root | grep -v -e '^a$' -e '^.pnpm-store$')" "the clone left files behind"
}

test_root_restore_clones_into_non_empty_root() {
  setup_vcs
  seed_remote
  git clone --quiet "$remote_url" source 2>/dev/null
  adapter git manifest source "$remote_url" >manifest
  make_project_root
  local changed
  changed="$(printf ".%s%s%s" "$US" "$(cat manifest)" "$RS" \
    | endpoint_exec --stdin "$root_endpoint" restore "$PWD/root" . git "$remote_url" '{}' 2>/dev/null | show_records)"
  assert_contains "$changed" "."
  assert_eq a "$(cat root/a)"
}

test_root_remove_git_with_nested_worktree() {
  setup_vcs
  seed_remote
  make_project_root
  endpoint_exec "$root_endpoint" clone "$PWD/root" . git "$remote_url" '{}' 2>/dev/null
  printf '/.pnpm-store/\n/feat/\n' >>root/.git/info/exclude
  git -C root worktree add --quiet --detach feat
  echo untracked >root/notes.md
  endpoint_exec "$root_endpoint" remove-root-checkout "$PWD/root" git 2>/dev/null
  assert_eq ".pnpm-store
notes.md" "$(ls -A root)"
}

test_root_remove_jj_with_nested_workspace() {
  setup_vcs
  seed_remote
  make_project_root
  endpoint_exec "$root_endpoint" clone "$PWD/root" . jj "$remote_url" '{}' 2>/dev/null
  printf '/.pnpm-store/\n/feat/\n' >>root/.git/info/exclude
  (cd root && jj workspace add --quiet feat) 2>/dev/null
  echo ignored >root/.pnpm-store/y
  echo new >root/new
  endpoint_exec "$root_endpoint" remove-root-checkout "$PWD/root" jj 2>/dev/null
  assert_eq ".pnpm-store" "$(ls -A root)" "jj tracks new files, so they are deleted"
  assert_eq "x
y" "$(ls root/.pnpm-store)"
}

test_root_checkout_rules_apply_everywhere() {
  setup_vcs
  seed_remote
  local side
  for side in left right; do
    mkdir -p "$side"
    endpoint_exec "$(local_endpoint "$PWD/$side")" clone "$PWD/$side" . git "$remote_url" '{}' 2>/dev/null
    printf '.env\n/feat/\n' >>"$side/.git/info/exclude"
    git -C "$side" worktree add --quiet --detach feat
  done
  echo L >left/.env
  echo L >left/sub/.env
  echo L >left/feat/.env
  engine_run merge "$(local_endpoint "$PWD/left")" "$(local_endpoint "$PWD/right")" project $'**/.env left' . git 2>/dev/null
  assert_eq ".env left merged none write
sub/.env left merged none write" "$(engine_actions)"
  assert_contains "$(engine_print_plan merge)" "feat/.env"
}

test_root_checkout_validation() {
  assert_eq "" "$(project_definition_errors $'checkouts:\n  - {path: ., vcs: git, url: u}\n')"
  assert_contains "$(project_definition_errors $'checkouts:\n  - {path: ., vcs: git, url: u}\n  - {path: a, vcs: git, url: v}\n')" \
    'a checkout at "." (the project root) must be the only checkout'
}
