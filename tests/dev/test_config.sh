# shellcheck shell=bash
# Tests of the project config validation and editing

test_config_project_yaml_errors() {
  local errors
  errors="$(project_yaml_errors $'env:\n  A: 1\nfoo: 1\ncheckouts:\n  - {path: a, vcs: git, url: u}\n  - {path: a/b, vcs: nope}\n')"
  assert_contains "$errors" "unknown field: foo"
  assert_contains "$errors" "env.A: expected a string"
  assert_contains "$errors" "checkouts[1]: missing field: url"
  assert_contains "$errors" "checkouts[1].vcs: expected one of: git, jj"
  assert_contains "$errors" "checkouts: nested paths: a and a/b"
  assert_eq "" "$(project_yaml_errors "")"
  assert_eq "" "$(project_yaml_errors $'env:\n  A: "1"\nsecrets: [s]\nhooks:\n  sync: x\ncheckouts:\n  - {path: a, vcs: jj, url: u, hooks: {sync: y}}\n')"
  assert_contains "$(project_yaml_errors 'a: [')" "invalid YAML"
}

test_config_files_rules_errors() {
  local errors
  errors="$(files_rules_errors $'# comment\n\nnotes/** left\n!x left\na b c\nfoo nope\n')"
  assert_eq "line 4: negated patterns are not supported: !x
line 5: expected \"<pattern> <strategy>\"
line 6: unknown strategy: nope" "$errors"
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
if [[ "$count" -eq 1 ]]; then echo "bad: ["; else echo "env: {A: b}"; fi
EOF
  chmod +x fake/bin/edit
  local result
  result="$(edit_until_valid project_yaml_errors "checkouts: []" 2>/dev/null)"
  DOTFILES_PATH="$real_dotfiles"
  assert_eq "env: {A: b}" "$result"
  assert_eq 2 "$(cat fake/bin/count)"
  assert_contains "$(cat fake/bin/input-2)" "# dev error: invalid YAML"
}

test_config_checkout_options_errors() {
  local errors
  errors="$(project_yaml_errors $'checkouts:\n  - {path: a, vcs: jj, url: u, options: [x]}\n  - {path: b, vcs: jj, url: u, options: {track: [""], foo: 1}}\n  - {path: c, vcs: git, url: u, options: {track: [main]}}\n  - {path: d, vcs: nope, url: u, options: {track: 1}}\n')"
  assert_contains "$errors" "checkouts[0].options: expected a mapping"
  assert_contains "$errors" "checkouts[1].options: unknown field: foo"
  assert_contains "$errors" "checkouts[1].options: track: expected a list of non-empty strings"
  assert_contains "$errors" "checkouts[2].options: unknown field: track"
  assert_not_contains "$errors" "checkouts[3].options"
  assert_eq "" "$(project_yaml_errors $'checkouts:\n  - path: a\n    vcs: jj\n    url: u\n    options:\n      track:\n        - main\n        - glob:task/*\n')"
}

test_config_add_checkout() {
  assert_eq "checkouts:
  - path: a
    vcs: jj
    url: u
    options:
      track:
        - main
        - glob:task/*" "$(add_checkout "checkouts: []" a jj u '{"track":["main","glob:task/*"]}')"
  assert_eq "checkouts:
  - path: a
    vcs: git
    url: u" "$(add_checkout "checkouts: []" a git u '{}')"
}
