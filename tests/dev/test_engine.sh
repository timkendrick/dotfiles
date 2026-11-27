# shellcheck shell=bash
# Tests of the merge engine, with local directories as sides

# Create a state config with the given "<pattern>=<strategy>" rules
state_config() {
  STATE_CONFIG_PATH="$PWD/state-config"
  local rule
  for rule in "$@"; do
    mkdir -p "state-config/$(dirname "${rule%%=*}")"
    ln -s "$STRATEGIES_PATH/${rule#*=}" "state-config/${rule%%=*}"
  done
}

write_file() {
  mkdir -p "$(dirname "$1")"
  printf '%s' "$2" >"$1"
}

# Print the actions of the last engine run as "<path> <strategy> <outcome> <left-op> <right-op>" lines
engine_actions() {
  tr "$RS$US" '\n ' <"$engine_dir/actions" | awk 'NF { print $1, $2, $3, $4, $5 }' | LC_ALL=C sort
}

test_engine_state_merge() {
  state_config zsh/history=zsh-history ssh/known_hosts=concat-dedupe-left 'dev/**=exclude'
  write_file left/zsh/history $': 1:0;a\n'
  write_file right/zsh/history $': 2:0;b\n'
  write_file left/ssh/known_hosts $'host1\n'
  write_file left/dev/key left-key
  write_file right/dev/key right-key
  write_file left/zsh/other left
  write_file right/zsh/other right
  write_file left/zsh/same same
  write_file right/zsh/same same
  local left right
  left="$(local_endpoint "$PWD/left")"
  right="$(local_endpoint "$PWD/right")"
  local plan
  local header
  header="$(engine_run merge "$left" "$right" state 2>/dev/null)"
  assert_eq "Files:" "$header"
  engine_run merge "$left" "$right" state >/dev/null 2>&1
  plan="$(engine_print_plan)"
  assert_eq "ssh/known_hosts concat-dedupe-left merged none write
zsh/history zsh-history merged write write" "$(engine_actions)"
  assert_contains "$plan" "zsh/other"
  assert_not_contains "$plan" "dev/key"
  assert_not_contains "$plan" "zsh/same"
  assert_contains "$plan" "Unmatched files (no state rules):"
  assert_eq $'Total:\n  2 files to sync, 22 B' "$(engine_print_total "$engine_dir")"
  [[ "$engine_refused" == false ]] || fail "the merge refused"
  engine_apply "$left" "$right" 2>/dev/null
  assert_eq $': 1:0;a\n: 2:0;b' "$(cat left/zsh/history)"
  assert_eq "$(cat left/zsh/history)" "$(cat right/zsh/history)"
  assert_eq host1 "$(cat right/ssh/known_hosts)"
  assert_eq right-key "$(cat right/dev/key)"
  assert_eq right "$(cat right/zsh/other)"
  engine_run merge "$left" "$right" state 2>/dev/null
  assert_eq "" "$(engine_actions)" "a second merge changes nothing"
}

test_engine_state_handoff() {
  state_config 'ssh/**=concat-dedupe-left' 'dev/**=exclude'
  write_file left/ssh/known_hosts $'host1\n'
  write_file right/ssh/known_hosts $'host2\n'
  write_file right/ssh/extra extra
  write_file right/dev/key right-key
  local left right
  left="$(local_endpoint "$PWD/left")"
  right="$(local_endpoint "$PWD/right")"
  engine_run handoff "$left" "$right" state 2>/dev/null
  assert_eq "ssh/extra left deleted none delete
ssh/known_hosts left merged none write" "$(engine_actions)"
  engine_apply "$left" "$right" 2>/dev/null
  assert_eq host1 "$(cat right/ssh/known_hosts)"
  [[ ! -e right/ssh/extra ]] || fail "the right-only file was not deleted"
  assert_eq right-key "$(cat right/dev/key)"
}

test_engine_conflict_and_ambiguous_rules() {
  state_config 'a/x*=left' 'a/*.log=right'
  mkdir -p state-config/b
  printf '#!/bin/sh\necho no >&2\nexit 1\n' >state-config/b/file
  chmod +x state-config/b/file
  write_file left/a/x.log l
  write_file left/b/file l
  write_file right/b/file r
  local left right plan
  left="$(local_endpoint "$PWD/left")"
  right="$(local_endpoint "$PWD/right")"
  engine_run merge "$left" "$right" state 2>/dev/null
  [[ "$engine_refused" == true ]] || fail "the merge did not refuse"
  plan="$(engine_print_plan)"
  assert_contains "$plan" "several rules of equal rank match"
  assert_contains "$plan" "conflict (custom, exit status 1): no"
}

test_engine_symlinks_and_modes() {
  state_config 'x/**=left'
  mkdir -p left/x
  printf 'run' >left/x/script
  chmod 755 left/x/script
  ln -s script left/x/link
  local left right
  left="$(local_endpoint "$PWD/left")"
  right="$(local_endpoint "$PWD/right")"
  engine_run merge "$left" "$right" state 2>/dev/null
  engine_apply "$left" "$right" 2>/dev/null
  [[ -x right/x/script ]] || fail "the mode was not copied"
  assert_eq script "$(readlink right/x/link)"
  engine_run merge "$left" "$right" state 2>/dev/null
  assert_eq "" "$(engine_actions)" "a second merge changes nothing"
}

test_engine_project_rules_and_boundaries() {
  setup_vcs
  local side
  for side in left right; do
    git clone --quiet "$remote_url" "$side/repo" 2>/dev/null
  done
  commit_file left/repo tracked
  printf '.env\nnode_modules/\n' >left/repo/.gitignore
  git -C left/repo add .gitignore
  git -C left/repo commit --quiet -m ignore
  git -C left/repo push --quiet origin main
  git -C right/repo pull --quiet origin main 2>/dev/null
  echo changed >right/repo/tracked
  write_file left/repo/.env LEFT
  write_file right/repo/.env RIGHT
  write_file left/repo/node_modules/a 1
  write_file left/repo/node_modules/b 2
  write_file left/notes/a.md a
  write_file right/notes/b.md b
  write_file left/tmp/out.csv x
  write_file left/scratch/big y
  local rules=$'notes/** left-else-right\n**/.env right\nrepo/.env left\nscratch/** exclude'
  local left right plan
  left="$(local_endpoint "$PWD/left")"
  right="$(local_endpoint "$PWD/right")"
  engine_run merge "$left" "$right" project "$rules" repo git 2>/dev/null
  assert_eq "notes/a.md left-else-right merged none write
notes/b.md left-else-right merged write none
repo/.env left merged none write" "$(engine_actions)"
  plan="$(engine_print_plan)"
  assert_contains "$plan" "repo/node_modules/                           2 files differ"
  assert_contains "$plan" "tmp/out.csv                                  left only"
  assert_not_contains "$plan" "repo/tracked"
  assert_not_contains "$plan" scratch
  assert_eq "repo|repo" "$(tr "$RS$US" '\n|' <"$engine_dir/changed-right" | grep .)"
}

test_engine_pattern_reaches_worktree() {
  local pattern worktree expected actual
  while IFS=' ' read -r pattern worktree expected; do
    actual=no
    if pattern_reaches_worktree "$pattern" "$worktree"; then
      actual=yes
    fi
    assert_eq "$expected" "$actual" "$pattern in $worktree"
  done <<'CASES'
grfn/.env grfn yes
grfn/**/.env grfn yes
/grfn/.env grfn yes
grfn/ grfn no
**/.env grfn no
.env grfn no
node_modules/ grfn no
other/.env grfn no
project/*/.tt/workspace project/bootstrap-cli-d35756ce yes
/project/*/.tt/workspace project/bootstrap-cli-d35756ce yes
project/bootstrap-*/.tt/workspace project/bootstrap-cli-d35756ce yes
project/bootstrap-???-*/x project/bootstrap-cli-d35756ce yes
project/[bc]*/x project/bootstrap-cli-d35756ce yes
project/[!b]*/x project/bootstrap-cli-d35756ce no
project/*/** project/bootstrap-cli-d35756ce yes
project/** project/bootstrap-cli-d35756ce no
project/**/.tt/workspace project/bootstrap-cli-d35756ce no
**/.tt/workspace project/bootstrap-cli-d35756ce no
*/.tt/workspace repo/task-tree no
repo/*/.tt/history repo/task-tree yes
repo/* repo/task-tree yes
repo/ repo/task-tree no
task/*/.tt/workspace repo/task-tree no
CASES
}

# shellcheck disable=SC2034
test_engine_project_rules_reach_glob_worktrees() {
  work_dir=""
  engine_init
  printf 'repo%sproject/ws-1%s' "$US" "$RS" >"$engine_dir/worktrees"
  printf '%s%s' project/ws-1/.tt/workspace "$RS" project/ws-1/.tt/history "$RS" >"$engine_dir/differences"
  local rules=$'/project/*/.tt/workspace exclude\n**/.tt/history left'
  assert_eq "project/ws-1/.tt/history|none||project/ws-1
project/ws-1/.tt/workspace|exclude|$STRATEGIES_PATH/exclude|project/ws-1" \
    "$(engine_resolve_project_rules "$engine_dir/differences" "$rules" | tr "$RS$US" '\n|' | grep . | LC_ALL=C sort)"
}

test_engine_human_size() {
  assert_eq "500 B" "$(human_size 500)"
  assert_eq "48.0 KB" "$(human_size 49152)"
}

# shellcheck disable=SC2034
test_engine_project_rules_group_paths_by_worktree() {
  work_dir=""
  engine_init
  printf 'repo%srepo%srepo%srepo-ws%srepo%sproject/a%s' "$US" "$RS" "$US" "$RS" "$US" "$RS" >"$engine_dir/worktrees"
  local i
  for ((i = 0; i < 3000; i++)); do
    printf 'repo/f%d%srepo-ws/f%d%sproject/a/f%d%snotes/f%d%s' "$i" "$RS" "$i" "$RS" "$i" "$RS" "$i" "$RS"
  done >"$engine_dir/differences"
  local resolved
  resolved="$(engine_resolve_project_rules "$engine_dir/differences" $'notes/** left\nrepo-ws/** exclude\n/project/*/** right' | tr "$RS$US" '\n|')"
  assert_eq 12000 "$(grep -c . <<<"$resolved")"
  assert_eq "repo/f7|none||repo" "$(grep '^repo/f7|' <<<"$resolved")"
  assert_eq "repo-ws/f7|exclude|$STRATEGIES_PATH/exclude|repo-ws" "$(grep '^repo-ws/f7|' <<<"$resolved")"
  assert_eq "project/a/f7|right|$STRATEGIES_PATH/right|project/a" "$(grep '^project/a/f7|' <<<"$resolved")"
  assert_eq "notes/f7|left|$STRATEGIES_PATH/left|" "$(grep '^notes/f7|' <<<"$resolved")"
}

# shellcheck disable=SC2329
test_engine_reads_only_files_that_exclude_rules_do_not_match() {
  write_file left/notes/a.md a
  write_file right/notes/a.md b
  write_file left/scratch/big x
  write_file right/scratch/big y
  write_file left/tmp/out.csv z
  local left right
  left="$(local_endpoint "$PWD/left")"
  right="$(local_endpoint "$PWD/right")"
  local real_endpoint_exec
  real_endpoint_exec="$(declare -f endpoint_exec)"
  eval "real_${real_endpoint_exec}"
  endpoint_exec() {
    local args=("$@")
    [[ "${args[0]}" != --stdin ]] || args=("${args[@]:1}")
    if [[ "${args[1]}" == records ]]; then
      tee -a records-input | real_endpoint_exec "$@"
    else
      real_endpoint_exec "$@"
    fi
  }
  engine_run merge "$left" "$right" project $'notes/** left\nscratch/** exclude' >/dev/null 2>&1
  local requested
  requested="$(tr "$RS" '\n' <records-input | LC_ALL=C sort -u)"
  assert_eq "notes/a.md
tmp/out.csv" "$requested"
  assert_eq "notes/a.md left merged none write" "$(engine_actions)"
  assert_contains "$(engine_print_plan)" "tmp/out.csv"
}

test_engine_project_state_merge() {
  write_file left/nvim/shada/main.shada left-shada
  write_file right/nvim/shada/main.shada right-shada
  write_file left/nvim/log left-log
  write_file right/nvim/log right-log
  write_file left/nvim/undo/a left-undo
  write_file left/mise/trusted right-only
  write_file left/other/x x
  local state='[{"name": "nvim", "files": [{"pattern": "log", "strategy": "exclude"}, {"pattern": "shada/**", "strategy": "left"}, {"pattern": "undo", "strategy": "left-else-right"}]}, {"name": "mise"}]'
  local left right header plan
  left="$(local_endpoint "$PWD/left")"
  right="$(local_endpoint "$PWD/right")"
  header="$(engine_run merge "$left" "$right" project-state "$state" 2>/dev/null)"
  assert_eq "State:" "$header"
  engine_run merge "$left" "$right" project-state "$state" >/dev/null 2>&1
  assert_eq "nvim/shada/main.shada left merged none write
nvim/undo/a left-else-right merged none write" "$(engine_actions)"
  plan="$(engine_print_plan)"
  assert_contains "$plan" "Unmatched state files (no project state rules):"
  assert_contains "$plan" "mise/trusted                                 left only"
  assert_not_contains "$plan" "nvim/log"
  assert_not_contains "$plan" "other/x"
  assert_eq "" "$(tr -d "$RS" <"$engine_dir/changed-right")" "state changes run no sync hooks"
  engine_apply "$left" "$right" 2>/dev/null
  assert_eq left-shada "$(cat right/nvim/shada/main.shada)"
  assert_eq left-undo "$(cat right/nvim/undo/a)"
  assert_eq right-log "$(cat right/nvim/log)"
  assert_eq false "$([[ -e right/other/x ]] && echo true || echo false)"
}

test_engine_project_state_rules_are_relative_to_the_directory() {
  write_file left/nvim/a/log 1
  write_file left/nvim/log 2
  write_file left/mise/log 3
  local state='[{"name": "nvim", "files": [{"pattern": "/log", "strategy": "left"}, {"pattern": "a/*", "strategy": "exclude"}]}, {"name": "mise", "files": [{"pattern": "log", "strategy": "left"}]}]'
  mkdir -p right
  engine_run merge "$(local_endpoint "$PWD/left")" "$(local_endpoint "$PWD/right")" project-state "$state" >/dev/null 2>&1
  assert_eq "mise/log left merged none write
nvim/log left merged none write" "$(engine_actions)"
}

test_engine_print_total_sums_runs() {
  write_file left/notes/a abc
  write_file left/nvim/x de
  local files_engine
  engine_run merge "$(local_endpoint "$PWD/left")" "$(local_endpoint "$PWD/right")" project $'notes/** left' >/dev/null 2>&1
  files_engine="$engine_dir"
  engine_run merge "$(local_endpoint "$PWD/left")" "$(local_endpoint "$PWD/right")" project-state '[{"name": "nvim", "files": [{"pattern": "**", "strategy": "left"}]}]' >/dev/null 2>&1
  assert_eq $'Total:\n  2 files to sync, 5 B' "$(engine_print_total "$files_engine" "$engine_dir")"
}
