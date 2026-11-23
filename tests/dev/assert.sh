# shellcheck shell=bash
# Assertions for the dev tests

fail() {
  echo "Assertion failed: $*" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local message="${3:-values differ}"
  if [[ "$expected" != "$actual" ]]; then
    {
      echo "Assertion failed: $message"
      echo "--- expected"
      printf '%s\n' "$expected"
      echo "--- actual"
      printf '%s\n' "$actual"
    } >&2
    exit 1
  fi
}

# Usage: assert_status <expected-status> <command>...
assert_status() {
  local expected="$1"
  shift
  local status=0
  ( "$@" ) >/dev/null 2>&1 || status=$?
  [[ "$status" -eq "$expected" ]] || fail "expected exit status $expected, got $status: $*"
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  [[ "$haystack" == *"$needle"* ]] || fail "expected output to contain: $needle"$'\n'"--- output"$'\n'"$haystack"
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  [[ "$haystack" != *"$needle"* ]] || fail "expected output not to contain: $needle"$'\n'"--- output"$'\n'"$haystack"
}

# Print RS/US-separated records with visible separators
show_records() {
  tr "$RS$US" '\n|'
}
TAB_CHAR=$'\t'
