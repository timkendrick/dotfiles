# shellcheck shell=bash
# Tests of the git and jj VCS adapters, with a local bare repository as the remote

adapter() {
  "$ADAPTERS_PATH/$1" "${@:2}"
}

# Isolate git and jj from the user configuration, and create a bare remote repository
setup_vcs() {
  export HOME="$PWD/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$PWD/gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  git config --global user.name Test
  git config --global user.email test@example.com
  git config --global init.defaultBranch main
  git config --global advice.detachedHead false
  export JJ_CONFIG="$PWD/jj.toml"
  printf '[user]\nname = "Test"\nemail = "test@example.com"\n' >"$JJ_CONFIG"
  git init --quiet --bare remote.git
  remote_url="$(cd remote.git && pwd -P)"
}

# Print the NUL-separated output of a command as lines
nul_lines() {
  "$@" | tr '\0' '\n'
}

commit_file() {
  local repo="$1"
  local file="$2"
  echo "$file" >"$repo/$file"
  git -C "$repo" add "$file"
  git -C "$repo" commit --quiet -m "$file"
}

test_adapter_git_detect_and_remotes() {
  setup_vcs
  git clone --quiet "$remote_url" repo 2>/dev/null
  mkdir repo/sub plain
  assert_status 0 adapter git detect repo
  assert_status 1 adapter git detect repo/sub
  assert_status 1 adapter git detect plain
  assert_status 1 adapter jj detect repo
  assert_eq "$remote_url" "$(adapter git remotes repo)"
}

test_adapter_git_check() {
  setup_vcs
  git clone --quiet "$remote_url" repo 2>/dev/null
  commit_file repo a
  git -C repo push --quiet origin main
  assert_eq "" "$(adapter git check repo "$remote_url")"

  commit_file repo b
  echo dirty >repo/a
  echo stash >repo/c
  local output
  output="$(adapter git check repo "$remote_url")"
  assert_contains "$output" "dirty${TAB_CHAR}refuse${TAB_CHAR}2 changed or untracked files in worktree ."
  assert_contains "$output" "unpushed${TAB_CHAR}refuse${TAB_CHAR}1 commits on branch main"

  git -C repo stash --quiet --include-untracked
  output="$(adapter git check repo "$remote_url")"
  assert_contains "$output" "stash${TAB_CHAR}warn"
  assert_not_contains "$output" dirty

  git -C repo checkout --quiet --detach HEAD
  commit_file repo d
  output="$(adapter git check repo "$remote_url")"
  assert_contains "$output" "2 commits on the detached HEAD of worktree ."

  assert_status 1 adapter git check repo /other/url
}

test_adapter_git_manifest_and_restore() {
  setup_vcs
  mkdir src dst
  git clone --quiet "$remote_url" src/source 2>/dev/null
  commit_file src/source a
  git -C src/source push --quiet origin main
  git -C src/source checkout --quiet -b feat
  commit_file src/source b
  git -C src/source push --quiet -u origin feat
  git -C src/source worktree add --quiet --detach ../source-wt main
  git -C src/source branch --quiet --track other origin/main

  adapter git manifest src/source "$remote_url" >manifest
  assert_eq "dev-vcs-manifest git 1" "$(head -n 1 manifest)"
  assert_contains "$(cat manifest)" "worktree${TAB_CHAR}../source-wt${TAB_CHAR}-"

  adapter git clone "$remote_url" dst/target '{}'
  local changed
  changed="$(nul_lines adapter git restore dst/target "$remote_url" manifest '{}')"
  assert_contains "$changed" "/target"
  assert_contains "$changed" "/dst/source-wt"
  assert_eq feat "$(git -C dst/target symbolic-ref --short HEAD)"
  assert_eq "$(git -C src/source rev-parse feat)" "$(git -C dst/target rev-parse HEAD)"
  assert_eq "$(git -C src/source rev-parse main)" "$(git -C dst/source-wt rev-parse HEAD)"
  assert_eq "origin/main" "$(git -C dst/target rev-parse --abbrev-ref "other@{upstream}")"
  assert_eq "" "$(nul_lines adapter git restore dst/target "$remote_url" manifest '{}')" "a second restore changes nothing"
  assert_eq "$(nul_lines adapter git worktrees src/source | sed 's#.*/##' | sort)" "source
source-wt"
}

test_adapter_git_files() {
  setup_vcs
  git clone --quiet "$remote_url" repo 2>/dev/null
  commit_file repo a
  printf 'ignored\n' >repo/.gitignore
  echo x >repo/ignored
  assert_eq "Ta
Iignored" "$(nul_lines adapter git files repo | sort -r)"
}

test_adapter_jj_check() {
  setup_vcs
  jj git clone --quiet "$remote_url" repo 2>/dev/null
  echo a >repo/a
  (cd repo && jj commit --quiet -m a && jj bookmark create --quiet main -r @- && jj git push --quiet --bookmark main) 2>/dev/null
  assert_eq "" "$(adapter jj check repo "$remote_url")"

  echo b >repo/b
  local output
  output="$(adapter jj check repo "$remote_url")"
  assert_contains "$output" "dirty${TAB_CHAR}refuse${TAB_CHAR}non-empty working copies in workspaces: default"
  assert_not_contains "$output" unpushed

  (cd repo && jj commit --quiet -m b && jj bookmark create --quiet feat -r @-) 2>/dev/null
  output="$(adapter jj check repo "$remote_url")"
  assert_contains "$output" "unpushed${TAB_CHAR}refuse${TAB_CHAR}1 commits not on remote origin (bookmarks: feat)"
  assert_not_contains "$output" dirty
}

test_adapter_jj_manifest_and_restore() {
  setup_vcs
  mkdir src dst
  jj git clone --quiet "$remote_url" src/source 2>/dev/null
  echo a >src/source/a
  (cd src/source && jj commit --quiet -m a && jj bookmark create --quiet main -r @- && jj git push --quiet --bookmark main) 2>/dev/null
  echo b >src/source/b
  (cd src/source && jj commit --quiet -m b && jj bookmark create --quiet feat -r @- && jj git push --quiet --bookmark feat) 2>/dev/null
  (cd src/source && jj workspace add --quiet --name second -r main ../source-second) 2>/dev/null

  adapter jj manifest src/source "$remote_url" >manifest
  assert_contains "$(cat manifest)" "workspace${TAB_CHAR}second${TAB_CHAR}../source-second"
  assert_contains "$(cat manifest)" "track${TAB_CHAR}feat"

  adapter jj clone "$remote_url" dst/target '{}' 2>/dev/null
  local changed
  changed="$(nul_lines adapter jj restore dst/target "$remote_url" manifest '{}')"
  assert_contains "$changed" "/dst/source-second"
  assert_eq "$(jj -R src/source --ignore-working-copy log --no-graph -r 'default@-' -T commit_id)" \
    "$(jj -R dst/target --ignore-working-copy log --no-graph -r 'default@-' -T commit_id)"
  assert_eq "$(jj -R src/source --ignore-working-copy log --no-graph -r 'second@-' -T commit_id)" \
    "$(jj -R dst/target --ignore-working-copy log --no-graph -r 'second@-' -T commit_id)"
  assert_contains "$(jj -R dst/target --ignore-working-copy bookmark list -T 'name ++ "\n"')" feat
  assert_eq "" "$(nul_lines adapter jj restore dst/target "$remote_url" manifest '{}')" "a second restore changes nothing"
}

test_adapter_jj_files() {
  setup_vcs
  jj git init --quiet repo 2>/dev/null
  printf 'ignored\n' >repo/.gitignore
  echo a >repo/a
  echo x >repo/ignored
  assert_eq "Ta
T.gitignore
Iignored" "$(nul_lines adapter jj files repo | sort -r)"
  assert_status 0 adapter jj detect repo
}

# Push one commit to the remote under each of the given branch names
push_branches() {
  [[ -d seed ]] || { git clone --quiet "$remote_url" seed 2>/dev/null && commit_file seed a; }
  local branch
  for branch in "$@"; do
    git -C seed push --quiet origin "HEAD:refs/heads/$branch" 2>/dev/null
  done
}

# Print the names of the tracked bookmarks of the remote "origin", sorted
tracked_bookmarks() {
  jj -R "$1" --ignore-working-copy bookmark list --all-remotes -T 'name ++ "\t" ++ remote ++ "\t" ++ tracked ++ "\n"' \
    | awk -F'\t' '$2 == "origin" && $3 == "true" { print $1 }' | LC_ALL=C sort
}

test_adapter_jj_clone_tracks_bookmarks() {
  setup_vcs
  push_branches main next task/a other
  adapter jj clone "$remote_url" repo '{"track":["next","glob:task/*"]}' 2>/dev/null
  assert_eq "main
next
task/a" "$(tracked_bookmarks repo)"
  assert_eq "(next) | (glob:task/*)" "$(jj -R repo config get remotes.origin.auto-track-bookmarks)"

  push_branches task/b zzz
  jj -R repo git fetch --quiet 2>/dev/null
  assert_eq "main
next
task/a
task/b" "$(tracked_bookmarks repo)" "a later fetch tracks the new matching bookmarks"
}

test_adapter_jj_restore_tracks_bookmarks() {
  setup_vcs
  push_branches main next other
  adapter jj clone "$remote_url" repo '{}' 2>/dev/null
  assert_eq main "$(tracked_bookmarks repo)"
  assert_status 1 jj -R repo config get remotes.origin.auto-track-bookmarks
  echo "dev-vcs-manifest jj 1" >manifest
  adapter jj restore repo "$remote_url" manifest '{"track":["next"]}' >/dev/null 2>&1
  assert_eq "main
next" "$(tracked_bookmarks repo)"
  assert_eq "(next)" "$(jj -R repo config get remotes.origin.auto-track-bookmarks)"
}

test_adapter_jj_restore_unsets_tracking() {
  setup_vcs
  push_branches main next
  adapter jj clone "$remote_url" repo '{"track":["next"]}' 2>/dev/null
  assert_eq "(next)" "$(jj -R repo config get remotes.origin.auto-track-bookmarks)"
  echo "dev-vcs-manifest jj 1" >manifest
  adapter jj restore repo "$remote_url" manifest '{}' >/dev/null 2>&1
  assert_status 1 jj -R repo config get remotes.origin.auto-track-bookmarks
}

test_adapter_jj_check_options() {
  setup_vcs
  push_branches main
  jj git clone --quiet "$remote_url" repo 2>/dev/null
  local key='remotes."origin".auto-track-bookmarks'
  assert_eq "" "$(adapter jj check-options repo "$remote_url" '{}')" "no patterns and no config"
  assert_eq "$(printf 'options\twarn\t%s is unset, expected "(main) | (glob:task/*)"' "$key")" \
    "$(adapter jj check-options repo "$remote_url" '{"track":["main","glob:task/*"]}')" "missing config"
  jj -R repo config set --repo remotes.origin.auto-track-bookmarks '"(main) | (glob:task/*)"'
  assert_eq "" "$(adapter jj check-options repo "$remote_url" '{"track":["main","glob:task/*"]}')" "matching config"
  assert_eq "$(printf 'options\twarn\t%s is "(main) | (glob:task/*)", expected "(main)"' "$key")" \
    "$(adapter jj check-options repo "$remote_url" '{"track":["main"]}')" "different config"
  assert_eq "$(printf 'options\twarn\t%s is "(main) | (glob:task/*)", expected unset' "$key")" \
    "$(adapter jj check-options repo "$remote_url" '{}')" "config without patterns"
}

test_adapter_git_check_options() {
  setup_vcs
  push_branches main
  git clone --quiet "$remote_url" git-repo 2>/dev/null
  assert_eq "" "$(adapter git check-options git-repo "$remote_url" '{}')"
}

test_adapter_jj_invalid_track_pattern() {
  setup_vcs
  push_branches main
  local output
  output="$(adapter jj clone "$remote_url" repo '{"track":["regex:("]}' 2>&1)"
  assert_contains "$output" "Warning: cannot track the bookmarks of origin that match: (regex:()"
  assert_status 0 adapter jj detect repo
  assert_status 1 jj -R repo config get remotes.origin.auto-track-bookmarks
}

test_adapter_options() {
  setup_vcs
  push_branches main
  jj git clone --quiet "$remote_url" repo 2>/dev/null
  assert_eq "{}" "$(adapter jj options repo "$remote_url")"
  jj -R repo config set --repo remotes.origin.auto-track-bookmarks '"main | glob:task/*"'
  assert_eq '{"track":["main | glob:task/*"]}' "$(adapter jj options repo "$remote_url")"
  git clone --quiet "$remote_url" git-repo 2>/dev/null
  assert_eq "{}" "$(adapter git options git-repo "$remote_url")"
}

test_adapter_validate_options() {
  assert_eq "" "$(adapter jj validate-options '{}')"
  assert_eq "" "$(adapter jj validate-options '{"track":[]}')"
  assert_eq "" "$(adapter jj validate-options '{"track":["main","glob:task/*"]}')"
  assert_eq "unknown field: foo
track: expected a list of non-empty strings" "$(adapter jj validate-options '{"track":["main",""],"foo":1}')"
  assert_eq "track: expected a list of non-empty strings" "$(adapter jj validate-options '{"track":"main"}')"
  assert_eq "expected a mapping" "$(adapter jj validate-options '[]')"
  assert_eq "expected a JSON object" "$(adapter jj validate-options '{')"
  assert_eq "" "$(adapter git validate-options '{}')"
  assert_eq "unknown field: track" "$(adapter git validate-options '{"track":[]}')"
}

# Print the remote manifest of a repository into the file "manifest"
write_remote_manifest() {
  local options="${3:-}"
  adapter "$1" remote-manifest "$2" "$remote_url" "${options:-"{}"}" >manifest
}

test_adapter_git_remote_manifest() {
  setup_vcs
  push_branches main next
  git clone --quiet "$remote_url" repo 2>/dev/null
  local main
  main="$(git -C seed rev-parse HEAD)"
  write_remote_manifest git repo
  assert_eq "dev-vcs-manifest git 1
worktree${TAB_CHAR}.${TAB_CHAR}main${TAB_CHAR}$main
branch${TAB_CHAR}main${TAB_CHAR}$main${TAB_CHAR}main" "$(cat manifest)"
  write_remote_manifest git repo '{"branch":"next"}'
  assert_contains "$(cat manifest)" "worktree${TAB_CHAR}.${TAB_CHAR}next${TAB_CHAR}$main"
  assert_status 1 adapter git remote-manifest repo "$remote_url" '{"branch":"nope"}'
}

test_adapter_git_check_restore() {
  setup_vcs
  push_branches main
  git clone --quiet "$remote_url" repo 2>/dev/null
  commit_file seed b
  git -C seed push --quiet origin HEAD:refs/heads/main 2>/dev/null
  write_remote_manifest git repo
  assert_eq "" "$(adapter git check-restore repo "$remote_url" manifest)" "a fast-forward has no findings"

  echo x >repo/untracked
  assert_contains "$(adapter git check-restore repo "$remote_url" manifest)" \
    "dirty${TAB_CHAR}refuse${TAB_CHAR}1 changed or untracked files in worktree ."
  rm repo/untracked

  git -C repo checkout --quiet -b feat
  assert_eq "non-fast-forward${TAB_CHAR}warn${TAB_CHAR}worktree . moves from feat to main" \
    "$(adapter git check-restore repo "$remote_url" manifest)"

  git -C repo checkout --quiet main
  commit_file repo local
  local output
  output="$(adapter git check-restore repo "$remote_url" manifest)"
  assert_contains "$output" "unpushed${TAB_CHAR}refuse${TAB_CHAR}1 commits on branch main that the restore makes unreachable"
  assert_contains "$output" "non-fast-forward${TAB_CHAR}warn${TAB_CHAR}worktree . moves from"

  git -C repo checkout --quiet --detach
  git -C repo branch --quiet --force main origin/main
  commit_file repo detached
  output="$(adapter git check-restore repo "$remote_url" manifest)"
  assert_contains "$output" "unpushed${TAB_CHAR}refuse${TAB_CHAR}2 commits on the detached HEAD of worktree . that the restore makes unreachable"
  assert_contains "$output" "non-fast-forward${TAB_CHAR}warn${TAB_CHAR}worktree . moves from a detached HEAD to main"

  adapter git restore repo "$remote_url" manifest '{}' >/dev/null 2>&1
  assert_eq "main $(git -C seed rev-parse HEAD)" "$(git -C repo symbolic-ref --short HEAD) $(git -C repo rev-parse HEAD)"
  assert_eq "" "$(adapter git check-restore repo "$remote_url" manifest)" "a restored worktree has no findings"
}

test_adapter_jj_remote_manifest() {
  setup_vcs
  push_branches main next
  jj git clone --quiet "$remote_url" repo 2>/dev/null
  local main
  main="$(git -C seed rev-parse HEAD)"
  write_remote_manifest jj repo
  assert_eq "dev-vcs-manifest jj 1
workspace${TAB_CHAR}default${TAB_CHAR}.${TAB_CHAR}$main" "$(cat manifest)"
  write_remote_manifest jj repo '{"branch":"next"}'
  assert_contains "$(cat manifest)" "$main"
  assert_status 1 adapter jj remote-manifest repo "$remote_url" '{"branch":"nope"}'
}

test_adapter_jj_check_restore() {
  setup_vcs
  push_branches main
  jj git clone --quiet "$remote_url" repo 2>/dev/null
  commit_file seed b
  git -C seed push --quiet origin HEAD:refs/heads/main 2>/dev/null
  write_remote_manifest jj repo
  assert_eq "" "$(adapter jj check-restore repo "$remote_url" manifest)" "a fast-forward has no findings"

  echo x >repo/file
  assert_eq "dirty${TAB_CHAR}refuse${TAB_CHAR}non-empty working copy in workspace default" \
    "$(adapter jj check-restore repo "$remote_url" manifest)"
  rm repo/file

  (cd repo && jj new --quiet 'root()' && echo side >side && jj commit --quiet -m side) 2>/dev/null
  assert_contains "$(adapter jj check-restore repo "$remote_url" manifest)" \
    "non-fast-forward${TAB_CHAR}warn${TAB_CHAR}workspace default moves from"

  adapter jj restore repo "$remote_url" manifest '{}' >/dev/null 2>&1
  assert_eq "$(git -C seed rev-parse HEAD)" "$(jj -R repo --ignore-working-copy log --no-graph -r @- -T commit_id)"
  assert_eq "" "$(adapter jj check-restore repo "$remote_url" manifest)" "a restored workspace has no findings"
}

test_adapter_validate_branch_option() {
  assert_eq "" "$(adapter git validate-options '{"branch":"main"}')"
  assert_eq "" "$(adapter jj validate-options '{"branch":"main","track":["main"]}')"
  assert_eq "branch: expected a non-empty string" "$(adapter git validate-options '{"branch":""}')"
  assert_eq "branch: expected a non-empty string" "$(adapter jj validate-options '{"branch":1}')"
}
