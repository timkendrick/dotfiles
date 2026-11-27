# shellcheck shell=bash
# Tests of the project config validation and editing

test_config_project_definition_errors() {
  local errors
  errors="$(project_definition_errors $'env:\n  A: 1\nfoo: 1\ncheckouts:\n  - {path: a, vcs: git, url: u}\n  - {path: a/b, vcs: nope}\n')"
  assert_contains "$errors" "unknown field: foo"
  assert_contains "$errors" "env.A: expected a string"
  assert_contains "$errors" "checkouts[1]: missing field: url"
  assert_contains "$errors" "checkouts[1].vcs: expected one of: git, jj"
  assert_contains "$errors" "checkouts: nested paths: a and a/b"
  assert_eq "" "$(project_definition_errors "")"
  assert_eq "" "$(project_definition_errors $'env:\n  A: "1"\nsecrets: [s]\nhooks:\n  sync: x\n  startup: s\n  shutdown: t\ncheckouts:\n  - {path: a, vcs: jj, url: u, hooks: {sync: y}}\n')"
  errors="$(project_definition_errors $'hooks:\n  startup: [x]\n  stop: x\ncheckouts:\n  - {path: a, vcs: jj, url: u, hooks: {startup: y, sync: 1}}\n')"
  assert_contains "$errors" "hooks.startup: expected a string"
  assert_contains "$errors" "hooks: unknown field: stop"
  assert_contains "$errors" "checkouts[0].hooks: unknown field: startup"
  assert_contains "$errors" "checkouts[0].hooks.sync: expected a string"
  assert_contains "$(project_definition_errors 'a: [')" "invalid YAML"
}

test_config_files_rules_errors() {
  assert_eq "line 5: expected \"<pattern> <strategy> [# <comment>]\"
line 7: expected \"<pattern> <strategy> [# <comment>]\"" \
    "$(files_rules_errors $'# comment\n\nnotes/** left  # keep\n!x left\na b c\nfoo nope\nbar # left\n')"
  assert_eq "files[1].pattern: negated patterns are not supported: !x
files[2].strategy: unknown strategy: nope" "$(files_rules_errors $'# comment\n\nnotes/** left  # keep\n!x left\nfoo nope\n')"
  assert_eq "" "$(files_rules_errors $'# comment\nnotes/** left  # keep\n')"
}

test_config_project_document_errors() {
  local errors
  errors="$(project_document_errors $'project:\n  foo: 1\nfiles:\n  - {pattern: "a b", strategy: nope, x: 1}\n  - pattern: "!x"\n  - 3\n  - {pattern: /, strategy: ""}\nextra: 1\n')"
  assert_eq "unknown field: extra
project: unknown field: foo
files[0]: unknown field: x
files[0].pattern: patterns cannot contain whitespace: a b
files[0].strategy: unknown strategy: nope
files[1]: missing field: strategy
files[1].pattern: negated patterns are not supported: !x
files[2]: expected a mapping
files[3].pattern: invalid pattern: /
files[3].strategy: expected a non-empty string" "$errors"
  assert_eq "missing field: project
missing field: files" "$(project_document_errors "{}")"
  assert_eq "the document must be a mapping with the keys project and files" "$(project_document_errors "- a")"
  assert_eq "the document must be a mapping with the keys project and files" "$(project_document_errors "")"
  assert_eq "files: expected a list" "$(project_document_errors $'project: {}\nfiles: "a left"\n')"
  assert_contains "$(project_document_errors 'a: [')" "invalid YAML"
  assert_eq "" "$(project_document_errors "$DEFAULT_PROJECT_DOCUMENT")"
  assert_eq "" "$(project_document_errors "$(fill_document_defaults "$(cat "$DOTFILES_PATH/config/dev/project-templates/default.yaml")")")"
}

test_config_fill_document_defaults() {
  assert_eq "$DEFAULT_PROJECT_DOCUMENT" "$(fill_document_defaults "")"
  assert_eq "# keep
project:
  # env
  env: {A: \"1\"}
files: []" "$(fill_document_defaults $'# keep\nproject:\n  # env\n  env: {A: "1"}\n')"
  assert_eq "files:
  - pattern: a
    strategy: left
project:
  checkouts: []" "$(fill_document_defaults $'files:\n  - pattern: a\n    strategy: left\n')"
}

test_config_document_files_lines() {
  local document
  document=$'project:\n  checkouts: []\nfiles:\n  # sessions\n  # of the agent\n  - pattern: a/** # pattern\n    strategy: left-else-right # keep both\n  - pattern: b\n    strategy: exclude\n    # after b\n# trailing\n'
  assert_eq "# sessions
# of the agent
a/** left-else-right  # pattern; keep both
b exclude
# after b
# trailing" "$(document_files_lines "$document")"
  assert_eq "" "$(document_files_lines "$DEFAULT_PROJECT_DOCUMENT")"
}

test_config_files_lines_to_yaml() {
  assert_eq "# sessions
- pattern: a/**
  strategy: left-else-right # keep both
- pattern: \"1\"
  strategy: exclude
# trailing" "$(files_lines_to_yaml $'# sessions\na/** left-else-right  # keep both\n\n1 exclude\n# trailing\n')"
  assert_eq "# only a comment
[]" "$(files_lines_to_yaml $'# only a comment\n')"
  assert_eq "[]" "$(files_lines_to_yaml "")"
}

test_config_files_round_trip_keeps_comments() {
  local document lines assembled
  document=$'project:\n  # env\n  env: {A: "1"}\nfiles:\n  # sessions\n  - pattern: a/**\n    strategy: left-else-right # keep both\n  # store\n  - pattern: b\n    strategy: exclude\n'
  lines="$(document_files_lines "$document")"
  assembled="$(assemble_document "$(document_project_yaml "$document")" "$(files_lines_to_yaml "$lines")")"
  assert_eq "$(normalize_document "$document")" "$assembled"
  assert_eq "$lines" "$(document_files_lines "$assembled")"
}

test_config_edit_reopens_on_errors() {
  local real_dotfiles="$DOTFILES_PATH"
  DOTFILES_PATH="$PWD/fake"
  mkdir -p fake/bin
  cat >fake/bin/edit <<'EOF'
#!/usr/bin/env bash
count="$(cat "$(dirname "$0")/count" 2>/dev/null || echo 0)"
count=$((count + 1))
echo "$count" >"$(dirname "$0")/count"
cat >"$(dirname "$0")/input-$count"
if [[ "$count" -eq 1 ]]; then echo "bad: ["; elif [[ "$count" -eq 2 ]]; then echo "project: {}"; else printf 'project: {env: {A: b}}\nfiles: []\n'; fi
EOF
  chmod +x fake/bin/edit
  local result
  result="$(edit_until_valid project_document_errors "$DEFAULT_PROJECT_DOCUMENT" 2>/dev/null)"
  DOTFILES_PATH="$real_dotfiles"
  assert_eq "project: {env: {A: b}}
files: []" "$result"
  assert_eq 3 "$(cat fake/bin/count)"
  assert_contains "$(cat fake/bin/input-2)" "# dev error: invalid YAML"
  assert_contains "$(cat fake/bin/input-3)" "# dev error: missing field: files"
}

test_config_checkout_options_errors() {
  local errors
  errors="$(project_definition_errors $'checkouts:\n  - {path: a, vcs: jj, url: u, options: [x]}\n  - {path: b, vcs: jj, url: u, options: {track: [""], foo: 1}}\n  - {path: c, vcs: git, url: u, options: {track: [main]}}\n  - {path: d, vcs: nope, url: u, options: {track: 1}}\n')"
  assert_contains "$errors" "checkouts[0].options: expected a mapping"
  assert_contains "$errors" "checkouts[1].options: unknown field: foo"
  assert_contains "$errors" "checkouts[1].options: track: expected a list of non-empty strings"
  assert_contains "$errors" "checkouts[2].options: unknown field: track"
  assert_not_contains "$errors" "checkouts[3].options"
  assert_eq "" "$(project_definition_errors $'checkouts:\n  - path: a\n    vcs: jj\n    url: u\n    options:\n      track:\n        - main\n        - glob:task/*\n')"
}

test_config_add_checkout() {
  assert_eq "project:
  checkouts:
    - path: a
      vcs: jj
      url: u
      options:
        track:
          - main
          - glob:task/*
files: []" "$(add_checkout "$DEFAULT_PROJECT_DOCUMENT" a jj u '{"track":["main","glob:task/*"]}')"
  assert_eq "project:
  # repositories
  checkouts:
    - path: a
      vcs: git
      url: u
files: []" "$(add_checkout $'project:\n  # repositories\n  checkouts: []\nfiles: []\n' a git u '{}')"
}

test_config_remove_checkout_keeps_comments() {
  assert_eq "project:
  # repositories
  checkouts:
    - {path: b, vcs: git, url: v} # second
files: []" "$(P=a edit_checkouts $'project:\n  # repositories\n  checkouts:\n    - {path: a, vcs: git, url: u}\n    - {path: b, vcs: git, url: v} # second\nfiles: []\n' 'del(.project.checkouts[] | select(.path == strenv(P)))')"
}

test_config_checkout_changes() {
  local old new
  old="$(yaml_to_json <<<$'checkouts:\n  - {path: a, vcs: git, url: u}\n  - {path: b, vcs: git, url: u}\n  - {path: c, vcs: git, url: u}\n  - {path: d, vcs: jj, url: u, hooks: {sync: x}}\n  - {path: e, vcs: jj, url: u}\n')"
  new="$(yaml_to_json <<<$'checkouts:\n  - {path: a, vcs: git, url: v}\n  - {path: b, vcs: jj, url: u}\n  - {path: c, vcs: git, url: u, options: {branch: next}}\n  - {path: d, vcs: jj, url: u}\n  - {path: e, vcs: jj, url: u}\n  - {path: f, vcs: git, url: w}\n')"
  assert_eq "url${TAB_CHAR}a${TAB_CHAR}git${TAB_CHAR}v${TAB_CHAR}{}
vcs${TAB_CHAR}b${TAB_CHAR}jj${TAB_CHAR}u${TAB_CHAR}{}
sync${TAB_CHAR}c${TAB_CHAR}git${TAB_CHAR}u${TAB_CHAR}{\"branch\":\"next\"}
sync${TAB_CHAR}f${TAB_CHAR}git${TAB_CHAR}w${TAB_CHAR}{}" "$(checkout_changes "$old" "$new")"
  assert_eq "" "$(checkout_changes "{}" '{"checkouts": []}')"
}

test_config_checkout_sync_hints() {
  local output
  output="$(checkout_sync_hints demo '{"checkouts": [{"path": "a", "vcs": "jj", "url": "u"}]}' \
    '{"checkouts": [{"path": "a", "vcs": "jj", "url": "v", "options": {"track": ["main"]}}, {"path": "b", "vcs": "git", "url": "w"}]}' 2>&1)"
  assert_contains "$output" "Point a remote of the repository at v"
  assert_contains "$output" "dev project checkout remove --project demo --path a && dev project checkout add --project demo --path a --vcs jj --url v --options '{\"track\":[\"main\"]}'"
  assert_contains "$output" "dev project checkout sync --project demo --path b"
}

test_config_checkout_replace_hint_quotes_options() {
  local output
  output="$(checkout_replace_hint demo a jj u '{"track":["it'"'"'s"]}' 2>&1)"
  assert_eq "{\"track\":[\"it's\"]}" "$(eval "printf '%s' ${output##*--options }")"
}

test_config_resolve_project_document() {
  work_dir=""
  opt_allow=""
  init_refusals
  local left right
  left=$'project:\n  checkouts: []\nfiles:\n  # sessions\n  - pattern: a/**\n    strategy: left-else-right\n'
  right=$'project:\n  checkouts: []\nfiles:\n  # store\n  - pattern: b\n    strategy: exclude # large\n'

  opt_config_strategy=""
  opt_files_strategy=concat-dedupe-left
  opt_state_strategy=""
  assert_eq "project:
  checkouts: []
files:
  # sessions
  - pattern: a/**
    strategy: left-else-right
  # store
  - pattern: b
    strategy: exclude # large" "$(resolve_project_document "$left" "$right")"
  assert_eq "" "$(cat "$refusals_file")"

  opt_files_strategy=""
  local output
  output="$(resolve_project_document "$left" "$right" 2>&1)"
  assert_contains "$output" "-- pattern: a/**"
  assert_contains "$output" "+- pattern: b"
  assert_contains "$(show_records <"$refusals_file")" "config|files differs: use --files-strategy <strategy>|not-allowable"
}

test_config_resolve_project_document_keeps_key_comments() {
  work_dir=""
  opt_allow=""
  init_refusals
  opt_config_strategy=""
  opt_files_strategy=concat-dedupe-left
  opt_state_strategy=""
  local left right expected
  left=$'# config\nproject: # definition\n  checkouts: []\n# rules\nfiles:\n  - pattern: a\n    strategy: left\n'
  right=$'# config\nproject: # definition\n  checkouts: []\n# rules\nfiles:\n  - pattern: b\n    strategy: left\n'
  expected="# config
project: # definition
  checkouts: []
# rules
files:
  - pattern: a
    strategy: left
  - pattern: b
    strategy: left"
  assert_eq "$expected" "$(resolve_project_document "$left" "$right")" "identical comments remain"

  right=$'# other\nproject:\n  checkouts: []\n# other rules\nfiles: # list\n  - pattern: b\n    strategy: left\n'
  assert_eq "$expected" "$(resolve_project_document "$left" "$right")" "the comments of the left side win"
}

# Stub the cluster access of "project edit". The editor prints the file edited.yaml.
# shellcheck disable=SC2329
setup_project_edit() {
  stored=$'project:\n  env: {A: "1"}\nfiles: []\n'
  stub_restarts=false
  DOTFILES_PATH="$PWD/fake"
  mkdir -p fake/bin
  printf '#!/usr/bin/env bash\ncat >/dev/null\ncat "%s/edited.yaml"\n' "$PWD" >fake/bin/edit
  chmod +x fake/bin/edit
  require_project() { :; }
  project_document() { printf '%s' "$stored"; }
  deployment_change_restarts() { [[ "$stub_restarts" == true ]]; }
  write_project_config() { echo written >>calls; }
  regenerate_project_deployment() { echo regenerated >>calls; }
  confirm_continue() { echo "confirm: $1" >>calls; [[ "$stub_confirm" == true ]] || exit 1; }
}

test_config_edit_confirms_a_restart() {
  setup_project_edit
  stub_confirm=true
  printf 'project:\n  env: {A: "2"}\nfiles: []\n' >edited.yaml
  local output
  output="$(cmd_project_edit demo 2>&1)"
  assert_eq "written
regenerated" "$(cat calls)" "no restart, no confirmation"

  rm calls
  stub_restarts=true
  output="$(cmd_project_edit demo 2>&1)"
  assert_contains "$output" '+  env: {A: "2"}'
  assert_eq "confirm: This will restart the running container to apply the change: demo
written
regenerated" "$(cat calls)"

  rm calls
  stub_confirm=false
  assert_status 1 cmd_project_edit demo
  assert_eq "confirm: This will restart the running container to apply the change: demo" "$(cat calls)" "an abort stores nothing"
}

test_config_edit_of_the_state_names_regenerates() {
  setup_project_edit
  stub_confirm=true
  printf 'project:\n  env: {A: "1"}\nfiles: []\nstate:\n  - name: nvim\n' >edited.yaml
  cmd_project_edit demo 2>/dev/null
  assert_eq "written
regenerated" "$(cat calls)"
}

test_config_edit_of_the_state_rules_does_not_regenerate() {
  setup_project_edit
  stub_restarts=true
  stored=$'project:\n  env: {A: "1"}\nfiles: []\nstate:\n  - name: nvim\n'
  printf 'project:\n  env: {A: "1"}\nfiles: []\nstate:\n  - name: nvim\n    files:\n      - {pattern: a, strategy: left}\n' >edited.yaml
  cmd_project_edit demo 2>/dev/null
  assert_eq written "$(cat calls)"
}

test_config_edit_of_the_rules_does_not_regenerate() {
  setup_project_edit
  stub_restarts=true
  printf 'project:\n  env: {A: "1"}\nfiles:\n  - pattern: a\n    strategy: left\n' >edited.yaml
  cmd_project_edit demo 2>/dev/null
  assert_eq written "$(cat calls)"
}

test_config_edit_stops_when_the_editor_fails() {
  setup_project_edit
  stub_restarts=true
  printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 1\n' >fake/bin/edit
  local status=0 output
  output="$(cmd_project_edit demo 2>&1)" || status=$?
  assert_eq 1 "$status"
  assert_contains "$output" "the editor failed"
  assert_not_contains "$output" "(edited)"
  assert_eq false "$([[ -e calls ]] && echo true || echo false)" "nothing is stored or confirmed"
}

# shellcheck disable=SC2329
test_config_write_project_config_validates() {
  kube() { echo "kube $*" >>calls; }
  assert_status 1 write_project_config demo ""
  assert_status 1 write_project_config demo "project: {}"
  assert_eq false "$([[ -e calls ]] && echo true || echo false)" "an invalid document is not applied"
}

test_config_state_list_errors() {
  assert_eq "state[0].files[1].strategy: unknown strategy: nope
state[1].name: expected a directory name of letters, digits, \".\", \"_\" and \"-\"
state[2]: unknown field: foo
state[3]: missing field: name
state[3].files: expected a list
state[4]: expected a mapping
state[5].name: expected a directory name of letters, digits, \".\", \"_\" and \"-\"
state: duplicate name: nvim" "$(project_document_errors $'project: {}\nfiles: []\nstate:\n  - name: nvim\n    files:\n      - {pattern: "**", strategy: exclude}\n      - {pattern: x, strategy: nope}\n  - {name: a/b}\n  - {name: nvim, foo: 1}\n  - files: 3\n  - 4\n  - {name: ..}\n')"
  assert_eq "state: expected a list" "$(project_document_errors $'project: {}\nfiles: []\nstate: x\n')"
  assert_eq "" "$(project_document_errors $'project: {}\nfiles: []\nstate:\n  - name: mise\n  - {name: nvim, files: []}\n')"
}

test_config_document_state_names() {
  assert_eq '["nvim","mise"]' "$(document_state_names $'project: {}\nfiles: []\nstate:\n  - name: nvim\n  - name: mise\n')"
  assert_eq '[]' "$(document_state_names "$DEFAULT_PROJECT_DOCUMENT")"
}

test_config_state_lines_round_trip() {
  local document lines assembled
  document=$'project: {}\nfiles: []\n# per-project state\nstate:\n  # editor\n  - name: nvim\n    files:\n      - pattern: \'**\'\n        strategy: exclude # skip\n      # history\n      - pattern: shada/**\n        strategy: left-else-right\n  - name: mise\n'
  lines="$(document_state_lines "$document")"
  assert_eq "# editor
nvim ** exclude  # skip
# history
nvim shada/** left-else-right
mise" "$lines"
  assembled="$(apply_key_comments "$(assemble_document "{}" "[]" "$(state_lines_to_yaml "$lines")")" "$(document_key_comments "$document")")"
  assert_eq "$(normalize_document "$document")" "$assembled"
  assert_eq "$lines" "$(document_state_lines "$assembled")"
}

test_config_state_lines_to_yaml_groups_by_name() {
  assert_eq "- name: nvim
  files:
    - pattern: '**'
      strategy: exclude
    - pattern: a
      strategy: left
- name: mise
# trailing" "$(state_lines_to_yaml $'nvim ** exclude\nmise\nnvim a left\nmise\n# trailing\n')"
  assert_eq "[]" "$(state_lines_to_yaml "")"
}

test_config_state_rules_errors() {
  assert_eq "line 2: expected \"<name> [<pattern> <strategy>] [# <comment>]\"" "$(state_rules_errors $'nvim # all\nnvim a\nmise\n')"
  assert_eq "state[0].files[0].strategy: unknown strategy: nope" "$(state_rules_errors $'nvim a nope\n')"
  assert_eq "" "$(state_rules_errors $'# c\nnvim ** exclude  # skip\nmise\n')"
}

test_config_resolve_project_document_state() {
  work_dir=""
  opt_allow=""
  init_refusals
  opt_config_strategy=""
  opt_files_strategy=""
  local left right
  left=$'project: {}\nfiles: []\nstate:\n  - name: nvim\n'
  right=$'project: {}\nfiles: []\nstate:\n  - name: mise\n'
  opt_state_strategy=concat-dedupe-left
  assert_eq "project: {}
files: []
state:
  - name: nvim
  - name: mise" "$(resolve_project_document "$left" "$right")"
  assert_eq "project: {}
files: []
state:
  - name: nvim" "$(resolve_project_document "$left" $'project: {}\nfiles: []\n')"
  opt_state_strategy=""
  resolve_project_document "$left" "$right" >/dev/null 2>&1
  assert_contains "$(show_records <"$refusals_file")" "config|state differs: use --state-strategy <strategy>|not-allowable"
}
