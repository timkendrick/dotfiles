# shellcheck shell=bash
# Tests of the SSH key helpers

# Generate a key pair at <path> with a comment
make_key() {
  ssh-keygen -q -t ed25519 -N '' -C "$2" -f "$1" </dev/null
}

test_sshkey_read_public_key_file() {
  make_key a "tk@laptop"
  make_key b "tk@desktop"
  assert_eq "$(cat a.pub)" "$(read_public_key_file a.pub)"
  printf '# comment\n\n%s\n' "$(cat a.pub)" >commented.pub
  assert_eq "$(cat a.pub)" "$(read_public_key_file commented.pub)"
  cat a.pub b.pub >two.pub
  assert_status 1 read_public_key_file two.pub
  : >empty.pub
  assert_status 1 read_public_key_file empty.pub
  assert_status 1 read_public_key_file a
  echo "not a key" >invalid.pub
  assert_status 1 read_public_key_file invalid.pub
  assert_status 1 read_public_key_file missing.pub
}

test_sshkey_fingerprints() {
  make_key a "tk at laptop"
  local expected
  expected="$(ssh-keygen -l -f a.pub | awk '{print $2}')"
  assert_eq "$expected${TAB_CHAR}ED25519${TAB_CHAR}tk at laptop" "$(public_key_fingerprints <a.pub)"
  assert_eq "$expected" "$(public_key_fingerprint "$(cat a.pub)")"
}

test_sshkey_authorized_keys_without() {
  make_key a "a"
  make_key b "b"
  local keys a_fingerprint b_fingerprint
  keys="$(cat a.pub b.pub)"
  a_fingerprint="$(public_key_fingerprint "$(cat a.pub)")"
  b_fingerprint="$(public_key_fingerprint "$(cat b.pub)")"
  assert_eq "$(cat b.pub)" "$(authorized_keys_without "$keys" "$a_fingerprint")"
  assert_eq "" "$(authorized_keys_without "$(cat b.pub)" "$b_fingerprint")"
  assert_status 1 authorized_keys_without "$(cat a.pub)" "$b_fingerprint"
  assert_status 1 authorized_keys_without "" "$a_fingerprint"
}

test_sshkey_authorized_keys_contain() {
  make_key a "a"
  make_key b "b"
  local a_fingerprint
  a_fingerprint="$(public_key_fingerprint "$(cat a.pub)")"
  assert_status 0 authorized_keys_contain "$(cat b.pub a.pub)" "$a_fingerprint"
  assert_status 1 authorized_keys_contain "$(cat b.pub)" "$a_fingerprint"
  assert_status 1 authorized_keys_contain "" "$a_fingerprint"
}
