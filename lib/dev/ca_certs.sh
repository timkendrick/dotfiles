# shellcheck shell=bash
# CA certificates that the project containers trust

# Sides whose Secret entries this command already copied, each followed by RS
ca_certs_refreshed_sides=""

# Print the CA certificate entries of the namespace as a JSON array
# Each entry has a name and a source: {"kind": "secret", "namespace", "name", "key"} or {"kind": "file"}.
ca_cert_entries() {
  local value
  value="$(setting ca-certs)"
  if [[ -z "$value" ]]; then
    echo '[]'
    return
  fi
  jq --exit-status 'type == "array"' <<<"$value" >/dev/null 2>&1 \
    || die "the ca-certs setting of namespace $namespace is not a JSON array"
  jq --compact-output '.' <<<"$value"
}

# Store the CA certificate entries in the settings
store_ca_cert_entries() {
  local entries="$1"
  if [[ "$(jq 'length' <<<"$entries")" -eq 0 ]]; then
    unset_setting ca-certs
  else
    set_setting ca-certs "$(jq --compact-output '.' <<<"$entries")"
  fi
}

# Print the names of the CA certificate entries, one per line
ca_cert_names() {
  jq --raw-output '.[].name' <<<"$(ca_cert_entries)"
}

# Print the source of a CA certificate entry as text, e.g. "cert-manager/root:ca.crt" or "file"
ca_cert_source_label() {
  jq --raw-output '
    .source
    | if .kind == "secret" then "\(.namespace)/\(.name):\(.key)"
      elif .kind == "file" then "file"
      else error("unknown CA certificate source: \(.kind)")
      end
  ' <<<"$1"
}

validate_ca_cert_name() {
  [[ "$1" =~ ^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$ ]] \
    || die "invalid CA certificate name: '$1' (expected at most 63 lowercase letters, digits and -, starting and ending with a letter or digit)"
}

# Print the ConfigMap key of a CA certificate entry
ca_cert_key() {
  echo "$1.crt"
}

# Print the data of the CA certificates ConfigMap as a JSON object, or an empty object if it does not exist
ca_certs_data() {
  kube get configmap "$CA_CERTS_CONFIGMAP" --output json 2>/dev/null | jq '.data // {}' || echo '{}'
}

# Replace the data of the CA certificates ConfigMap, or delete the ConfigMap if the data is empty
write_ca_certs_data() {
  local data="$1"
  if [[ "$(jq 'length' <<<"$data")" -eq 0 ]]; then
    kube delete configmap "$CA_CERTS_CONFIGMAP" --ignore-not-found >/dev/null
    return
  fi
  local configmap
  configmap="$(jq --null-input --arg name "$CA_CERTS_CONFIGMAP" --argjson data "$data" '{
    apiVersion: "v1",
    kind: "ConfigMap",
    metadata: {name: $name, labels: {"app.kubernetes.io/part-of": "dev", "app.kubernetes.io/component": "ca-certificates"}},
    data: $data
  }')"
  if resource_exists configmap "$CA_CERTS_CONFIGMAP"; then
    is_dev_resource configmap "$CA_CERTS_CONFIGMAP" \
      || die "namespace $namespace has a ConfigMap $CA_CERTS_CONFIGMAP that dev did not create"
    kube replace --filename - <<<"$configmap" >/dev/null
  else
    kube create --filename - <<<"$configmap" >/dev/null
  fi
}

# Write each PEM certificate of stdin to <dir>/<n>.pem, numbered from 1, and print the number of certificates
split_pem_certificates() {
  local dir="$1"
  mkdir -p "$dir"
  awk -v dir="$dir" '
    /^-----BEGIN CERTIFICATE-----/ { count++; file = dir "/" count ".pem"; inside = 1 }
    inside { print > file }
    inside && /^-----END CERTIFICATE-----/ { inside = 0; close(file) }
    END { print count + 0 }
  '
}

certificate_subject() {
  openssl x509 -noout -subject -nameopt RFC2253 -in "$1" | sed 's/^subject= *//'
}

# Print the expiry date of a certificate file as YYYY-MM-DD
certificate_expiry() {
  openssl x509 -noout -enddate -in "$1" | sed 's/^notAfter=//' | awk '{
    months = "JanFebMarAprMayJunJulAugSepOctNovDec"
    printf "%s-%02d-%02d\n", $4, (index(months, $1) + 2) / 3, $2
  }'
}

# Check that a PEM text holds one or more certificates that openssl can parse
# Print the reason and return 1 if it does not. Warn about certificates that are not CAs or that expired.
# Usage: check_ca_cert_pem <label> <pem>
check_ca_cert_pem() {
  local label="$1"
  local pem="$2"
  ensure_work_dir
  local dir count index file
  dir="$(mktemp -d "$work_dir/pem.XXXXXX")" || return 1
  count="$(split_pem_certificates "$dir" <<<"$pem")" || return 1
  if [[ "$count" -eq 0 ]]; then
    print_text "$label contains no PEM certificate"
    return 1
  fi
  for ((index = 1; index <= count; index++)); do
    file="$dir/$index.pem"
    if ! openssl x509 -noout -in "$file" >/dev/null 2>&1; then
      print_text "$label: certificate $index of $count is not valid"
      return 1
    fi
    if ! openssl x509 -noout -text -in "$file" | grep -q 'CA:TRUE'; then
      warn "$label: certificate $index of $count ($(certificate_subject "$file")) is not a CA certificate"
    fi
    if ! openssl x509 -noout -checkend 0 -in "$file" >/dev/null; then
      warn "$label: certificate $index of $count ($(certificate_subject "$file")) expired on $(certificate_expiry "$file")"
    fi
  done
}

# Print the PEM text of a key of a Secret, which can be in another namespace
# Print the reason and return 1 if the Secret or the key does not exist.
# Usage: read_secret_ca_cert <namespace> <secret> <key>
read_secret_ca_cert() {
  local source_namespace="$1"
  local secret="$2"
  local key="$3"
  local output value
  if ! output="$(kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$source_namespace" \
    get secret "$secret" --output json 2>&1)"; then
    print_text "cannot read secret $source_namespace/$secret: $output"
    return 1
  fi
  value="$(jq --raw-output --arg key "$key" '.data[$key] // empty' <<<"$output")" || return 1
  if [[ -z "$value" ]]; then
    print_text "secret $source_namespace/$secret has no key $key"
    return 1
  fi
  local pem
  if ! pem="$(printf '%s' "$value" | base64 --decode 2>/dev/null)"; then
    print_text "key $key of secret $source_namespace/$secret is not valid base64"
    return 1
  fi
  print_text "$pem"
}

# Print the identifier of the current side, for ca_certs_refreshed_sides
ca_certs_side_id() {
  printf '%s|%s|%s' "$kubeconfig" "$context" "$namespace"
}

# Copy the certificates of the Secret entries again
# A missing or invalid source keeps the last copy, with a warning.
copy_secret_ca_certs() {
  ca_certs_refreshed_sides+="$(ca_certs_side_id)$RS"
  local entries
  entries="$(jq --compact-output '[.[] | select(.source.kind == "secret")]' <<<"$(ca_cert_entries)")"
  [[ "$(jq 'length' <<<"$entries")" -gt 0 ]] || return 0
  local data changed=false entry name key pem current reason fallback source_namespace secret secret_key
  data="$(ca_certs_data)"
  while IFS= read -r entry; do
    name="$(jq --raw-output '.name' <<<"$entry")"
    source_namespace="$(jq --raw-output '.source.namespace' <<<"$entry")"
    secret="$(jq --raw-output '.source.name' <<<"$entry")"
    secret_key="$(jq --raw-output '.source.key' <<<"$entry")"
    key="$(ca_cert_key "$name")"
    current="$(jq --raw-output --arg key "$key" '.[$key] // empty' <<<"$data")"
    fallback="the containers do not trust it"
    [[ -z "$current" ]] || fallback="keeping the last copy"
    if ! pem="$(read_secret_ca_cert "$source_namespace" "$secret" "$secret_key")"; then
      warn "CA certificate $name: $pem: $fallback"
      continue
    fi
    [[ "$pem" != "$current" ]] || continue
    if ! reason="$(check_ca_cert_pem "CA certificate $name" "$pem")"; then
      warn "$reason: $fallback"
      continue
    fi
    data="$(jq --arg key "$key" --arg pem "$pem" '.[$key] = $pem + "\n"' <<<"$data")"
    changed=true
    log "Copied CA certificate $name from $(ca_cert_source_label "$entry")"
  done < <(jq --compact-output '.[]' <<<"$entries")
  [[ "$changed" == false ]] || write_ca_certs_data "$data"
}

# Copy the certificates of the Secret entries again, once per side and command
refresh_ca_certs() {
  [[ "$RS$ca_certs_refreshed_sides" != *"$RS$(ca_certs_side_id)$RS"* ]] || return 0
  copy_secret_ca_certs
}

# ---------------------------------------------------------------------------
# Backups
# ---------------------------------------------------------------------------

# Print the CA certificate entries for a namespace backup, as a JSON array
# File entries hold their PEM text in a "pem" field. Secret entries hold only their source.
ca_certs_backup_entries() {
  jq --compact-output --argjson data "$(ca_certs_data)" \
    'map(if .source.kind == "file" then . + {pem: ($data[.name + ".crt"] // "")} else . end)' \
    <<<"$(ca_cert_entries)"
}

# Exit with an error unless the CA certificate entries of a namespace backup are valid
# Usage: check_backup_ca_certs <entries-json> <backup-path>
check_backup_ca_certs() {
  local entries="$1"
  local path="$2"
  jq --exit-status '
    type == "array"
    and (map(.name) | unique | length) == length
    and all(.[];
      (.name | type) == "string"
      and (
        (.source.kind == "secret" and .pem == null
          and ([.source.namespace, .source.name, .source.key] | all(type == "string")))
        or (.source.kind == "file" and (.pem | type) == "string")
      ))
  ' <<<"$entries" >/dev/null 2>&1 || die "$path has invalid CA certificate entries"
  local entry name reason
  while IFS= read -r entry; do
    name="$(jq --raw-output '.name' <<<"$entry")"
    validate_ca_cert_name "$name"
    [[ "$(jq --raw-output '.source.kind' <<<"$entry")" == file ]] || continue
    reason="$(check_ca_cert_pem "CA certificate $name of $path" "$(jq --raw-output '.pem' <<<"$entry")")" \
      || die "$reason"
  done < <(jq --compact-output '.[]' <<<"$entries")
}

# Replace the CA certificate entries with those of a namespace backup, and copy the certificates
# The caller saves the settings.
# Usage: restore_ca_certs <entries-json>
restore_ca_certs() {
  local entries="$1"
  write_ca_certs_data "$(jq '[.[] | select(.source.kind == "file") | {key: (.name + ".crt"), value: .pem}] | from_entries' <<<"$entries")"
  store_ca_cert_entries "$(jq 'map(del(.pem))' <<<"$entries")"
  copy_secret_ca_certs
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

log_ca_certs_restart_commands() {
  # shellcheck disable=SC2046
  log_restart_commands "Restart the running project containers to apply the change:" $(running_projects)
}

# Usage: cmd_ca_certs_add <name> [<file>]
# Without a file, the source is the Secret of --from-secret.
cmd_ca_certs_add() {
  local name="$1"
  local file="${2:-}"
  validate_ca_cert_name "$name"
  local entries
  entries="$(ca_cert_entries)"
  if jq --exit-status --arg name "$name" 'any(.[]; .name == $name)' <<<"$entries" >/dev/null \
    && [[ "$opt_overwrite" == false ]]; then
    die "CA certificate $name exists: use --overwrite to replace it"
  fi
  local source pem
  if [[ -n "$file" ]]; then
    [[ -f "$file" ]] || die "file not found: $file"
    source='{"kind": "file"}'
    pem="$(cat "$file")"
  else
    [[ "$opt_from_secret" =~ ^([^/]+)/([^/]+)$ ]] \
      || die "invalid secret: $opt_from_secret (expected <namespace>/<name>)"
    local source_namespace="${BASH_REMATCH[1]}" secret="${BASH_REMATCH[2]}"
    local key="${opt_keys[0]:-$DEFAULT_CA_CERT_KEY}"
    source="$(jq --null-input --compact-output --arg namespace "$source_namespace" --arg name "$secret" --arg key "$key" \
      '{kind: "secret", namespace: $namespace, name: $name, key: $key}')"
    pem="$(read_secret_ca_cert "$source_namespace" "$secret" "$key")" || die "$pem"
  fi
  local entry reason
  entry="$(jq --null-input --compact-output --arg name "$name" --argjson source "$source" '{name: $name, source: $source}')"
  reason="$(check_ca_cert_pem "CA certificate $name" "$pem")" || die "$reason"
  write_ca_certs_data "$(jq --arg key "$(ca_cert_key "$name")" --arg pem "$pem" '.[$key] = $pem + "\n"' <<<"$(ca_certs_data)")"
  store_ca_cert_entries "$(jq --argjson entry "$entry" 'map(select(.name != $entry.name)) + [$entry]' <<<"$entries")"
  save_settings
  log "Added CA certificate $name from $(ca_cert_source_label "$entry")"
  log_ca_certs_restart_commands
}

cmd_ca_certs_remove() {
  local name="$1"
  local entries
  entries="$(ca_cert_entries)"
  jq --exit-status --arg name "$name" 'any(.[]; .name == $name)' <<<"$entries" >/dev/null \
    || die "namespace $namespace has no CA certificate $name"
  write_ca_certs_data "$(jq --arg key "$(ca_cert_key "$name")" 'del(.[$key])' <<<"$(ca_certs_data)")"
  store_ca_cert_entries "$(jq --arg name "$name" 'map(select(.name != $name))' <<<"$entries")"
  save_settings
  log "Removed CA certificate $name"
  log_ca_certs_restart_commands
}

# Print one line per certificate: the entry name, the source, the subject and the expiry date
cmd_ca_certs_list() {
  local entries
  entries="$(ca_cert_entries)"
  if [[ "$(jq 'length' <<<"$entries")" -eq 0 ]]; then
    log "Namespace $namespace has no CA certificates"
    return
  fi
  ensure_work_dir
  local data entry name label pem dir count index
  data="$(ca_certs_data)"
  while IFS= read -r entry; do
    name="$(jq --raw-output '.name' <<<"$entry")"
    label="$(ca_cert_source_label "$entry")"
    pem="$(jq --raw-output --arg key "$(ca_cert_key "$name")" '.[$key] // empty' <<<"$data")"
    if [[ -z "$pem" ]]; then
      printf '%s\t%s\t%s\n' "$name" "$label" "(not copied)"
      continue
    fi
    dir="$(mktemp -d "$work_dir/list.XXXXXX")"
    count="$(split_pem_certificates "$dir" <<<"$pem")"
    for ((index = 1; index <= count; index++)); do
      printf '%s\t%s\t%s\t%s\n' "$name" "$label" \
        "$(certificate_subject "$dir/$index.pem")" "$(certificate_expiry "$dir/$index.pem")"
    done
  done < <(jq --compact-output '.[]' <<<"$entries")
}

# Usage: cmd_namespace_ca_certs <action> [<argument>...]
cmd_namespace_ca_certs() {
  local action="$1"
  shift
  case "$action" in
    add)
      require_option "--name <name>" "$opt_name"
      [[ ${#opt_keys[@]} -le 1 ]] || usage_error "$command_key accepts one --key <key>"
      if [[ -n "$opt_from_secret" ]]; then
        expect_args 0 0
        cmd_ca_certs_add "$opt_name"
      else
        expect_args 1 1
        [[ ${#opt_keys[@]} -eq 0 ]] || usage_error "$command_key accepts --key only with --from-secret"
        cmd_ca_certs_add "$opt_name" "$1"
      fi
      ;;
    list) expect_args 0 0; cmd_ca_certs_list ;;
    remove) expect_args 0 0; require_option "--name <name>" "$opt_name"; cmd_ca_certs_remove "$opt_name" ;;
    *) usage_error "Unknown command: $command_key" ;;
  esac
}
