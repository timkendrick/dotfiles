# shellcheck shell=bash
# Tests of the .env files that dev imports and edits, and of the env loader of the dev containers
# The .env lines in single quotes contain $ and backslashes for dev, not for bash.
# shellcheck disable=SC2016

LITERAL_FIXTURE="$TESTS_PATH/fixtures/literal.env"
LITERAL_EXPECTED="$TESTS_PATH/fixtures/literal.expected"

# Print NAME=value<NUL> for each variable that a file of POSIX shell assignments sets
print_expected_assignments() {
  (
    # shellcheck source=/dev/null
    source "$1"
    local name
    while IFS= read -r name; do
      printf '%s=%s\0' "$name" "${!name}"
    done < <(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$1")
  )
}

test_env_import_reads_the_literal_fixture() {
  print_expected_assignments "$LITERAL_EXPECTED" >expected
  read_env_file "$LITERAL_FIXTURE" >actual
  cmp expected actual || fail "the values of $LITERAL_FIXTURE differ from $LITERAL_EXPECTED"
}

# Print the reason why dev refuses a .env line
refusal() {
  printf '%s\n' "$1" >a.env
  { (read_env_file a.env) >/dev/null; } 2>&1 || true
}

test_env_import_expands_home_to_the_container_home() {
  env_home_dir=/Users/tk
  printf '%s\n' 'A=$HOME/a' 'B="${HOME}b"' "C='\$HOME'" 'D="\$HOME"' >a.env
  assert_eq 'A=/Users/tk/a
B=/Users/tkb
C=$HOME
D=$HOME' "$(read_env_file a.env | tr '\0' '\n')"
}

# shellcheck disable=SC2034 # set_env_home_dir reads namespace and settings_json
test_env_home_dir_is_the_container_home() {
  namespace=ns
  settings_json='{"username": "tk"}'
  set_env_home_dir
  assert_eq /Users/tk "$env_home_dir"
  settings_json='{}'
  assert_contains "$( (set_env_home_dir) 2>&1)" "namespace ns has no username setting"
}

test_env_import_refuses_lines_outside_the_subset() {
  env_home_dir=/Users/tk
  assert_contains "$(refusal 'A=$USER')" 'a.env:1: A: $HOME and ${HOME} are the only expansions'
  assert_contains "$(refusal 'A=$HOMEDIR')" 'a.env:1: A: $HOME and ${HOME} are the only expansions'
  assert_contains "$(refusal 'A="${HOME:-x}"')" 'a.env:1: A: $HOME and ${HOME} are the only expansions'
  assert_contains "$(refusal 'A="cost $5"')" 'a.env:1: A: $HOME and ${HOME} are the only expansions'
  assert_contains "$(refusal 'A=a\b')" 'a.env:1: A: an unquoted value cannot contain \, use quotes'
  assert_contains "$(refusal 'A="a\"')" 'a.env:1: A: a double-quoted value cannot end with a backslash'
  assert_contains "$(refusal 'export B=2')" 'a.env:1: invalid environment variable name: export B'
  assert_contains "$(refusal 'NO_EQUALS')" 'a.env:1: expected NAME=value, found: NO_EQUALS'
}

test_env_import_reports_the_line_number() {
  printf '# comment\n\nA=1\nB=$x\n' >a.env
  assert_contains "$({ (read_env_file a.env) >/dev/null; } 2>&1)" 'a.env:4: B: $HOME and ${HOME} are the only expansions'
}

# shellcheck disable=SC2154 # parse_env_line sets env_line_value
test_env_format_round_trips() {
  local value
  for value in '' 'plain' 'a b' $'two\nlines\n' 'a"b' "it's" 'a$b' 'a`b`' 'a\b' 'a\nb' "\\" '$HOME'; do
    parse_env_line "X=$(format_env_value "$value")"
    assert_eq "$value" "$env_line_value"
  done
  assert_eq '"a\\b\"c\$d\`e\nf"' "$(format_env_value $'a\\b"c$d`e\nf')"
}

# The stubs and the variables replace the inputs of cmd_env_edit.
# shellcheck disable=SC2034,SC2329
test_env_edit_round_trips_the_values() {
  DOTFILES_PATH="$PWD/dotfiles"
  mkdir -p dotfiles/bin
  printf '#!/usr/bin/env bash\ncat\n' >dotfiles/bin/edit
  chmod +x dotfiles/bin/edit
  local original='{}' key value
  for key in PLAIN MULTI QUOTES; do
    case "$key" in
      PLAIN) value='value' ;;
      MULTI) value=$'line1\nline2\n' ;;
      QUOTES) value='a"b'\''c$d\e' ;;
    esac
    original="$(ENCODED="$(printf '%s' "$value" | base64_encode)" jq --arg key "$key" '.[$key] = env.ENCODED' <<<"$original")"
  done
  secret_data() { printf '%s' "$original"; }
  set_env_home_dir() { env_home_dir=/Users/tk; }
  write_secret_data() { printf '%s' "$2" >stored.json; }
  opt_secret=dev-env
  opt_project=""
  work_dir=""
  cmd_env_edit 2>/dev/null
  for key in PLAIN MULTI QUOTES; do
    assert_eq "$(jq --raw-output --arg key "$key" '.[$key]' <<<"$original")" \
      "$(jq --raw-output --arg key "$key" '.[$key]' stored.json)"
  done
}

# Write two env directories with one env var per file
write_env_dirs() {
  mkdir -p secrets startup
  printf '%s\n' '$HOME/secret' >secrets/SECRET
  printf 'from-secret' >secrets/OVERRIDDEN
  printf 'x' >secrets/not-a-name
  printf 'from-startup' >startup/OVERRIDDEN
}

# shellcheck disable=SC2034 # load_dev_env reads DEV_ENV_DIRS
test_env_loader_dev_env_dirs() {
  write_env_dirs
  (
    DEV_ENV_DIRS="$PWD/secrets:$PWD/missing:$PWD/startup"
    load_dev_env
    assert_eq '$HOME/secret from-startup' "$SECRET $OVERRIDDEN"
  )
}

test_env_loader_without_dev_env_dirs() {
  (
    unset DEV_ENV_DIRS
    load_dev_env
  )
}
