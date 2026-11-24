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
  assert_eq "$(nul_lines adapter git workspaces src/source | sed 's#.*/##' | sort)" "source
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
