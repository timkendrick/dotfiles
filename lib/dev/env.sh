# shellcheck shell=bash
# Environment variable secrets

# Print the JSON data of a secret, or an empty object if the secret does not exist
secret_data() {
  kube get secret "$1" --output json 2>/dev/null | jq '.data // {}' || echo '{}'
}

# Replace the data of a secret with the given base64-encoded JSON object, creating the secret if needed
write_secret_data() {
  local secret="$1"
  local data="$2"
  local existing
  if existing="$(kube get secret "$secret" --output json 2>/dev/null)"; then
    jq --argjson data "$data" '.data = $data | .metadata.labels["app.kubernetes.io/part-of"] = "dev"' <<<"$existing" | kube replace --filename - >/dev/null
  else
    jq --null-input --arg name "$secret" --argjson data "$data" \
      '{apiVersion: "v1", kind: "Secret", type: "Opaque", metadata: {name: $name, labels: {"app.kubernetes.io/part-of": "dev"}}, data: $data}' \
      | kube create --filename - >/dev/null
  fi
}

base64_encode() {
  base64 | tr -d '\n'
}

cmd_env_list() {
  local secret
  local keys
  for secret in "$DEFAULT_ENV_SECRET" $(mounted_env_secrets); do
    if resource_exists secret "$secret"; then
      keys=($(secret_data "$secret" | jq --raw-output 'keys[]'))
      if [[ ${#keys[@]} -eq 0 ]]; then
        echo "$secret: (no keys)"
      else
        echo "$secret (${#keys[@]} keys):"
        printf '  %s\n' "${keys[@]}"
      fi
    else
      echo "$secret: (secret does not exist)"
    fi
  done
  if [[ " $DEFAULT_ENV_SECRET $(mounted_env_secrets) " != *" $opt_secret "* ]]; then
    echo "$opt_secret (not mounted): $(secret_data "$opt_secret" | jq --raw-output 'keys | join(" ")')"
  fi
}

cmd_env_get() {
  local key="$1"
  local value
  value="$(secret_data "$opt_secret" | jq --raw-output --arg key "$key" '.[$key] // empty')"
  [[ -n "$value" ]] || die "$opt_secret has no key $key"
  printf '%s' "$value" | base64 --decode
}

cmd_env_set() {
  local key="$1"
  is_valid_env_name "$key" || die "invalid environment variable name: $key"
  local value
  if [[ -t 0 ]]; then
    read -r -s -p "Value for $key: " value
    echo >&2
  else
    value="$(cat)"
  fi
  local data
  data="$(secret_data "$opt_secret" | ENCODED="$(printf '%s' "$value" | base64_encode)" jq --arg key "$key" '.[$key] = env.ENCODED')"
  write_secret_data "$opt_secret" "$data"
  log "Set $key in $opt_secret"
}

cmd_env_unset() {
  local data key
  data="$(secret_data "$opt_secret")"
  for key in "$@"; do
    data="$(jq --arg key "$key" 'del(.[$key])' <<<"$data")"
  done
  write_secret_data "$opt_secret" "$data"
  log "Removed $* from $opt_secret"
}

# Print the KEY=VALUE pairs of a .env file, one per NUL-terminated entry
# The file is read like the zsh-env loader reads it: comment lines are skipped, and xargs splits the
# remaining text into words and removes quotes.
read_env_file() {
  grep -v '^#' "$1" | xargs printf '%s\0'
}

cmd_env_import() {
  local data='{}'
  if [[ "$opt_replace" == false ]]; then
    data="$(secret_data "$opt_secret")"
  fi
  local seen=" " file entry key value
  for file in "$@"; do
    [[ -f "$file" ]] || die "file not found: $file"
    while IFS= read -r -d '' entry; do
      [[ -n "$entry" ]] || continue
      [[ "$entry" == *=* ]] || die "$file: expected KEY=VALUE, found: ${entry%%=*}"
      key="${entry%%=*}"
      value="${entry#*=}"
      is_valid_env_name "$key" || die "$file: invalid environment variable name: $key"
      [[ "$seen" != *" $key "* ]] || die "$key is set by more than one of the imported files"
      seen+="$key "
      data="$(ENCODED="$(printf '%s' "$value" | base64_encode)" jq --arg key "$key" '.[$key] = env.ENCODED' <<<"$data")"
    done < <(read_env_file "$file")
  done
  write_secret_data "$opt_secret" "$data"
  local keys=($seen)
  log "Imported ${#keys[@]} values into $opt_secret:"
  for key in "${keys[@]}"; do
    log "  $key"
  done
}

cmd_env_edit() {
  work_dir="$(mktemp -d)"
  trap 'rm -rf "$work_dir"' EXIT
  chmod 700 "$work_dir"
  local data key value
  data="$(secret_data "$opt_secret")"
  for key in $(jq --raw-output 'keys[]' <<<"$data"); do
    value="$(jq --raw-output --arg key "$key" '.[$key]' <<<"$data" | base64 --decode)"
    [[ "$value" != *$'\n'* ]] || die "$key has a multi-line value: use \"dev env set $key\" instead"
    printf '%s=%s\n' "$key" "$value" >>"$work_dir/env"
  done
  touch "$work_dir/env"
  "$DOTFILES_PATH/bin/edit" <"$work_dir/env" >"$work_dir/edited"
  local edited='{}' line
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" == *=* ]] || die "expected KEY=VALUE, found: $line"
    key="${line%%=*}"
    value="${line#*=}"
    is_valid_env_name "$key" || die "invalid environment variable name: $key"
    edited="$(ENCODED="$(printf '%s' "$value" | base64_encode)" jq --arg key "$key" '.[$key] = env.ENCODED' <<<"$edited")"
  done <"$work_dir/edited"
  write_secret_data "$opt_secret" "$edited"
  log "Updated $opt_secret"
}

# Re-apply the dev container manifests, if the dev container exists
reapply_dev_container() {
  if resource_exists deployment dev; then
    resolve_placement
    apply_dev_container
  else
    log "The change takes effect on the next \"dev start\""
  fi
}

cmd_env_mount() {
  local secret="$1"
  [[ "$secret" != "$DEFAULT_ENV_SECRET" ]] || die "$DEFAULT_ENV_SECRET is always mounted"
  if [[ " $(mounted_env_secrets) " == *" $secret "* ]]; then
    log "$secret is already mounted"
    return
  fi
  resource_exists secret "$secret" || log "Warning: secret $secret does not exist in namespace $namespace yet"
  set_setting env-secrets "$(echo "$(mounted_env_secrets) $secret" | xargs)"
  save_settings
  log "Mounted $secret at $ENV_MOUNT_DIR/$secret"
  reapply_dev_container
}

cmd_env_unmount() {
  local secret="$1"
  local remaining="" name
  for name in $(mounted_env_secrets); do
    [[ "$name" == "$secret" ]] || remaining+=" $name"
  done
  if [[ "$(echo "$remaining" | xargs)" == "$(mounted_env_secrets)" ]]; then
    log "$secret is not mounted"
    return
  fi
  set_setting env-secrets "$(echo "$remaining" | xargs)"
  save_settings
  log "Unmounted $secret"
  reapply_dev_container
}

cmd_env() {
  [[ ${#positionals[@]} -ge 1 ]] || { usage >&2; exit 1; }
  local action="${positionals[0]}"
  local args=("${positionals[@]:1}")
  case "$action" in
    list) [[ ${#args[@]} -eq 0 ]] || { usage >&2; exit 1; }; cmd_env_list ;;
    get) [[ ${#args[@]} -eq 1 ]] || { usage >&2; exit 1; }; cmd_env_get "${args[0]}" ;;
    set) [[ ${#args[@]} -eq 1 ]] || { usage >&2; exit 1; }; cmd_env_set "${args[0]}" ;;
    unset) [[ ${#args[@]} -ge 1 ]] || { usage >&2; exit 1; }; cmd_env_unset "${args[@]}" ;;
    import) [[ ${#args[@]} -ge 1 ]] || { usage >&2; exit 1; }; cmd_env_import "${args[@]}" ;;
    edit) [[ ${#args[@]} -eq 0 ]] || { usage >&2; exit 1; }; cmd_env_edit ;;
    mount) [[ ${#args[@]} -eq 1 ]] || { usage >&2; exit 1; }; cmd_env_mount "${args[0]}" ;;
    unmount) [[ ${#args[@]} -eq 1 ]] || { usage >&2; exit 1; }; cmd_env_unmount "${args[0]}" ;;
    *) log "Unknown env subcommand: $action"; usage >&2; exit 1 ;;
  esac
}

