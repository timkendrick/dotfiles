# shellcheck shell=bash
# Tests of the CA certificate entries

# Replace the cluster access of the CA certificate commands with local files
# The ConfigMap data is in configmap.json. A Secret key <namespace>/<name>:<key> is the file
# secrets/<namespace>_<name>_<key>. Each read of a Secret appends a line to secret-reads.
# shellcheck disable=SC2034,SC2329
stub_ca_certs() {
  work_dir="$PWD/work"
  mkdir -p "$work_dir" secrets
  namespace=ns
  kubeconfig=""
  context=""
  kube_args=()
  opt_overwrite=false
  opt_from_secret=""
  opt_keys=()
  settings_json='{}'
  ca_certs_refreshed_sides=""
  echo '{}' >configmap.json
  : >secret-reads
  save_settings() { :; }
  ca_certs_data() { cat configmap.json; }
  write_ca_certs_data() { printf '%s\n' "$1" >configmap.json; echo write >>configmap-writes; }
  running_projects() { echo grfn; }
  global_options_hint() { :; }
  read_secret_ca_cert() {
    echo "$1/$2:$3" >>secret-reads
    local file="secrets/$1_$2_$3"
    if [[ ! -f "$file" ]]; then
      print_text "cannot read secret $1/$2"
      return 1
    fi
    cat "$file"
  }
}

# Write a self-signed certificate to a file
# Usage: make_certificate <file> <common-name> [ca|leaf]
make_certificate() {
  local constraints="critical,CA:TRUE"
  [[ "${3:-ca}" == ca ]] || constraints="CA:FALSE"
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work_dir/key.pem" -out "$1" -days 2 \
    -subj "/CN=$2" -addext "basicConstraints=$constraints" >/dev/null 2>&1
}

configmap_value() {
  jq --raw-output --arg key "$1" '.[$key] // empty' configmap.json
}

test_ca_certs_add_file() {
  stub_ca_certs
  make_certificate corp.pem "Corp Root"
  cmd_ca_certs_add corp corp.pem 2>log
  local output
  output="$(cat log)"
  assert_eq '[{"name":"corp","source":{"kind":"file"}}]' "$(setting ca-certs)"
  assert_eq "$(cat corp.pem)" "$(configmap_value corp.crt)"
  assert_contains "$output" "Added CA certificate corp from file"
  assert_contains "$output" "dev project restart --project grfn"
  assert_eq "" "$(cat secret-reads)"
}

test_ca_certs_add_secret() {
  stub_ca_certs
  make_certificate secrets/cert-manager_root_ca.crt "Local Root"
  opt_from_secret=cert-manager/root
  cmd_ca_certs_add local-ca 2>/dev/null
  assert_eq '[{"name":"local-ca","source":{"kind":"secret","namespace":"cert-manager","name":"root","key":"ca.crt"}}]' \
    "$(setting ca-certs)"
  assert_eq "$(cat secrets/cert-manager_root_ca.crt)" "$(configmap_value local-ca.crt)"
  assert_eq "cert-manager/root:ca.crt" "$(ca_cert_source_label "$(jq --compact-output '.[0]' <<<"$(ca_cert_entries)")")"

  make_certificate secrets/other_tls_bundle.pem "Other Root"
  opt_from_secret=other/tls
  opt_keys=(bundle.pem)
  cmd_ca_certs_add other 2>/dev/null
  assert_eq "local-ca other" "$(ca_cert_names | xargs)"
  assert_eq "$(cat secrets/other_tls_bundle.pem)" "$(configmap_value other.crt)"
}

test_ca_certs_add_refusals() {
  stub_ca_certs
  make_certificate corp.pem "Corp Root"
  echo "not a certificate" >invalid.pem
  assert_status 1 cmd_ca_certs_add Corp corp.pem
  assert_status 1 cmd_ca_certs_add -corp corp.pem
  assert_status 1 cmd_ca_certs_add corp missing.pem
  assert_status 1 cmd_ca_certs_add corp invalid.pem
  opt_from_secret=cert-manager/missing
  assert_status 1 cmd_ca_certs_add corp
  opt_from_secret=no-namespace
  assert_status 1 cmd_ca_certs_add corp
  opt_from_secret=""
  assert_eq "" "$(setting ca-certs)"
  assert_eq "" "$(configmap_value corp.crt)"

  cmd_ca_certs_add corp corp.pem 2>/dev/null
  make_certificate replacement.pem "Replacement Root"
  assert_status 1 cmd_ca_certs_add corp replacement.pem
  assert_eq "$(cat corp.pem)" "$(configmap_value corp.crt)"
  opt_overwrite=true
  cmd_ca_certs_add corp replacement.pem 2>/dev/null
  assert_eq "$(cat replacement.pem)" "$(configmap_value corp.crt)"
  assert_eq 1 "$(jq 'length' <<<"$(ca_cert_entries)")"
}

test_ca_certs_add_warns_about_leaf_certificates() {
  stub_ca_certs
  make_certificate leaf.pem "leaf.example" leaf
  local output
  output="$(cmd_ca_certs_add leaf leaf.pem 2>&1)"
  assert_contains "$output" "certificate 1 of 1 (CN=leaf.example) is not a CA certificate"
  assert_eq "$(cat leaf.pem)" "$(configmap_value leaf.crt)"
}

test_ca_certs_remove() {
  stub_ca_certs
  make_certificate a.pem "Root A"
  make_certificate b.pem "Root B"
  cmd_ca_certs_add a a.pem 2>/dev/null
  cmd_ca_certs_add b b.pem 2>/dev/null
  cmd_ca_certs_remove a 2>log
  assert_contains "$(cat log)" "dev project restart --project grfn"
  assert_eq '[{"name":"b","source":{"kind":"file"}}]' "$(setting ca-certs)"
  assert_eq "" "$(configmap_value a.crt)"
  assert_eq "$(cat b.pem)" "$(configmap_value b.crt)"
  assert_status 1 cmd_ca_certs_remove a
  cmd_ca_certs_remove b 2>/dev/null
  assert_eq "" "$(setting ca-certs)"
  assert_eq '{}' "$(jq --compact-output '.' configmap.json)"
}

test_ca_certs_list() {
  stub_ca_certs
  make_certificate a.pem "Root A"
  make_certificate b.pem "Root B"
  cat a.pem b.pem >bundle.pem
  cmd_ca_certs_add bundle bundle.pem 2>/dev/null
  make_certificate secrets/cert-manager_root_ca.crt "Local Root"
  opt_from_secret=cert-manager/root
  cmd_ca_certs_add local-ca 2>/dev/null
  jq --null-input --arg pem "$(cat bundle.pem)" '{"bundle.crt": $pem}' >configmap.json
  local output expiry
  output="$(cmd_ca_certs_list)"
  expiry="$(certificate_expiry a.pem)"
  [[ "$expiry" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "unexpected expiry date: $expiry"
  assert_eq "bundle${TAB_CHAR}file${TAB_CHAR}CN=Root A${TAB_CHAR}$expiry
bundle${TAB_CHAR}file${TAB_CHAR}CN=Root B${TAB_CHAR}$(certificate_expiry b.pem)
local-ca${TAB_CHAR}cert-manager/root:ca.crt${TAB_CHAR}(not copied)" "$output"
}

# Add a Secret entry, and reset the records of Secret reads, ConfigMap writes and refreshed sides
add_refresh_entry() {
  make_certificate secrets/cert-manager_root_ca.crt "Local Root"
  opt_from_secret=cert-manager/root
  cmd_ca_certs_add local-ca 2>/dev/null
  make_certificate file.pem "File Root"
  cmd_ca_certs_add file file.pem 2>/dev/null
  : >secret-reads
  rm -f configmap-writes
  ca_certs_refreshed_sides=""
}

test_ca_certs_refresh_unchanged() {
  stub_ca_certs
  add_refresh_entry
  refresh_ca_certs 2>/dev/null
  assert_eq "cert-manager/root:ca.crt" "$(cat secret-reads)"
  [[ ! -f configmap-writes ]] || fail "an unchanged source wrote the ConfigMap"
}

test_ca_certs_refresh_changed() {
  stub_ca_certs
  add_refresh_entry
  make_certificate secrets/cert-manager_root_ca.crt "Renewed Root"
  local output
  output="$(refresh_ca_certs 2>&1)"
  assert_contains "$output" "Copied CA certificate local-ca from cert-manager/root:ca.crt"
  assert_eq "$(cat secrets/cert-manager_root_ca.crt)" "$(configmap_value local-ca.crt)"
  assert_eq "$(cat file.pem)" "$(configmap_value file.crt)"
}

test_ca_certs_refresh_missing_or_invalid() {
  stub_ca_certs
  add_refresh_entry
  local previous output
  previous="$(configmap_value local-ca.crt)"
  rm secrets/cert-manager_root_ca.crt
  output="$(refresh_ca_certs 2>&1)"
  assert_contains "$output" "Warning: CA certificate local-ca: cannot read secret cert-manager/root: keeping the last copy"
  assert_eq "$previous" "$(configmap_value local-ca.crt)"
  [[ ! -f configmap-writes ]] || fail "a missing source wrote the ConfigMap"

  ca_certs_refreshed_sides=""
  echo "not a certificate" >secrets/cert-manager_root_ca.crt
  output="$(refresh_ca_certs 2>&1)"
  assert_contains "$output" "Warning: CA certificate local-ca contains no PEM certificate: keeping the last copy"
  assert_eq "$previous" "$(configmap_value local-ca.crt)"

  ca_certs_refreshed_sides=""
  echo '{}' >configmap.json
  output="$(refresh_ca_certs 2>&1)"
  assert_contains "$output" "the containers do not trust it"
}

test_ca_certs_refresh_once_per_side() {
  stub_ca_certs
  add_refresh_entry
  refresh_ca_certs 2>/dev/null
  refresh_ca_certs 2>/dev/null
  assert_eq 1 "$(grep -c . secret-reads)"
  namespace=other
  refresh_ca_certs 2>/dev/null
  assert_eq 2 "$(grep -c . secret-reads)"
}

test_ca_certs_refresh_without_entries() {
  stub_ca_certs
  ca_certs_data() { fail "a refresh without Secret entries read the ConfigMap"; }
  refresh_ca_certs
  assert_eq "" "$(cat secret-reads)"
}
