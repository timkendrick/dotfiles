# shellcheck shell=bash
# Tests of the envfile command
# The .env lines in single quotes contain expansions for envfile, not for bash.
# shellcheck disable=SC2016

LITERAL_FIXTURE="$TESTS_PATH/fixtures/literal.env"
LITERAL_EXPECTED="$TESTS_PATH/fixtures/literal.expected"

# Print the NAME=value assignments of envfile, one per line
# Usage: envfile_lines <envfile argument>...
envfile_lines() {
  "$ENVFILE" --format nul "$@" | tr '\0' '\n'
}

# Write the lines of stdin to a file
# Usage: write_file <file> <<'EOF'
write_file() {
  cat >"$1"
}

# Print NAME=value<NUL> for each variable that a file of POSIX shell assignments sets
print_expected_assignments() {
  (
    # shellcheck source=/dev/null
    source "$1"
    local name
    while IFS= read -r name; do
      printf '%s=%s\0' "$name" "${!name}"
    done < <(sed -n 's/^\(export \)\{0,1\}\([A-Za-z_][A-Za-z0-9_]*\)=.*/\2/p' "$1")
  )
}

test_envfile_reads_the_literal_fixture() {
  print_expected_assignments "$LITERAL_EXPECTED" >expected
  "$ENVFILE" --no-expand --format nul "$LITERAL_FIXTURE" >actual
  cmp expected actual || fail "the values of $LITERAL_FIXTURE differ from $LITERAL_EXPECTED"
}

test_envfile_quotes_and_escapes() {
  write_file a.env <<'EOF'
UNQUOTED=a\b\ c\$d\\e
SINGLE='a\b $HOME'
DOUBLE="a\b \$ \\ \" \` \n end"
EOF
  assert_eq 'UNQUOTED=ab c$d\e
SINGLE=a\b $HOME
DOUBLE=a\b $ \ " ` 
 end' "$(envfile_lines a.env)"
}

test_envfile_expansions() {
  write_file a.env <<'EOF'
BARE=$HOME/a
BRACED=${HOME}b
LONGER=$HOMEDIR
DEFAULT=${UNSET:-default} ${EMPTY:-default} ${EMPTY-default} ${HOME:-default}
ALTERNATIVE=${UNSET:+alt}|${EMPTY:+alt}|${EMPTY+alt}|${HOME:+alt}
LENGTH=${#HOME} ${#UNSET}
PREFIX=${HOME#/} ${HOME##*/} ${HOME#?}
SUFFIX=${HOME%/*} ${HOME%%/*}x ${HOME%[a-z]}
POSIX_PATTERN=${PAREN#(a} ${PAREN%\b}
NESTED=${UNSET:-${HOME}/x}
SINGLE='$HOME'
DOUBLE="$HOME ${UNSET:-"q"}"
EOF
  assert_eq 'BARE=/h/me/a
BRACED=/h/meb
LONGER=
DEFAULT=default default  /h/me
ALTERNATIVE=||alt|alt
LENGTH=5 0
PREFIX=h/me me h/me
SUFFIX=/h x /h/m
POSIX_PATTERN=b (a
NESTED=/h/me/x
SINGLE=$HOME
DOUBLE=/h/me "q"' "$(envfile_lines --env HOME=/h/me --env EMPTY= --env 'PAREN=(ab' a.env)"
}

test_envfile_reads_earlier_assignments_across_files() {
  printf 'A=one\nA=$A-two\n' >a.env
  printf 'B=$A-three\n' >b.env
  assert_eq 'A=one
A=one-two
B=one-two-three' "$(envfile_lines a.env b.env)"
}

test_envfile_ignores_its_own_environment() {
  printf 'A=${HOME:-unset}\n' >a.env
  assert_eq 'A=unset' "$(envfile_lines a.env)"
}

test_envfile_keeps_unsupported_syntax() {
  write_file a.env <<'EOF'
COMMAND=$(echo hi) `echo hi`
ZSH_FLAGS=${(f)x}
POSITIONAL=$1 $@
AT_END=a$
UNTERMINATED=${HOME
EOF
  assert_eq 'COMMAND=$(echo hi) `echo hi`
ZSH_FLAGS=${(f)x}
POSITIONAL=$1 $@
AT_END=a$
UNTERMINATED=${HOME' "$(envfile_lines --env HOME=/h a.env)"
}

test_envfile_skips_invalid_lines() {
  write_file a.env <<'EOF'
# comment

A=1
export B=2
NO_EQUALS
1BAD=x
C=${X:=y}
D=${X:?y}
E=${X:-y
F=6
EOF
  local status=0
  "$ENVFILE" --format nul a.env >out 2>err || status=$?
  assert_eq 1 "$status"
  assert_eq 'A=1
F=6' "$(tr '\0' '\n' <out)"
  assert_eq 'a.env:4: skipped invalid line (expected NAME=value)
a.env:5: skipped invalid line (expected NAME=value)
a.env:6: skipped invalid line (expected NAME=value)
a.env:7: skipped C: ${X:=...} is not supported
a.env:8: skipped D: ${X:?...} is not supported
a.env:9: skipped E: missing } in ${...}' "$(<err)"
}

test_envfile_no_expand_refuses_expansions() {
  printf 'A=$HOME\nB=${HOME}\nC="\\$HOME"\nD=a$\nE=$(x)\n' >a.env
  local status=0
  "$ENVFILE" --no-expand --env HOME=/h --format nul a.env >out 2>err || status=$?
  assert_eq 1 "$status"
  assert_eq 'C=$HOME
D=a$
E=$(x)' "$(tr '\0' '\n' <out)"
  assert_eq 'a.env:1: skipped A: expansions are not allowed
a.env:2: skipped B: expansions are not allowed' "$(<err)"
}

test_envfile_export_format_is_sourceable() {
  print_expected_assignments "$LITERAL_EXPECTED" >expected
  "$ENVFILE" --no-expand "$LITERAL_FIXTURE" >exported
  print_expected_assignments exported >actual
  cmp expected actual || fail "sourcing the export format gives other values"
}

test_envfile_envfile_format_round_trips() {
  "$ENVFILE" --no-expand --format envfile "$LITERAL_FIXTURE" >rendered.env
  "$ENVFILE" --no-expand --format nul "$LITERAL_FIXTURE" >expected
  "$ENVFILE" --no-expand --format nul rendered.env >actual
  cmp expected actual || fail "the envfile format does not read back to the same values"
}

test_envfile_reports_unreadable_files() {
  printf 'A=1\n' >a.env
  local status=0
  "$ENVFILE" missing.env a.env >out 2>err || status=$?
  assert_eq 1 "$status"
  assert_eq "export A='1'" "$(<out)"
  assert_eq 'missing.env: cannot read the file' "$(<err)"
}

test_envfile_usage_errors() {
  local status=0
  "$ENVFILE" >/dev/null 2>err || status=$?
  assert_eq 1 "$status"
  assert_contains "$(<err)" "Missing <file> argument"
  status=0
  "$ENVFILE" --env 1BAD=x a.env >/dev/null 2>err || status=$?
  assert_eq 1 "$status"
  assert_contains "$(<err)" "Invalid --env value: 1BAD=x"
  "$ENVFILE" --help | grep -q '^Usage: envfile' || fail "--help prints no usage"
}
