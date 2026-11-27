# shellcheck shell=bash
# Environment variable secrets

# Write the data of the managed secret
write_env_secret() {
  if [[ -n "$opt_project" ]]; then
    write_secret_data "$opt_secret" "$1" "$PROJECT_LABEL=$opt_project"
  else
    write_secret_data "$opt_secret" "$1"
  fi
}

# Print the keys of a secret
print_secret_keys() {
  local secret="$1"
  local note="${2:-}"
  if ! resource_exists secret "$secret"; then
    echo "$secret$note: (secret does not exist)"
    return
  fi
  local keys
  keys="$(secret_data "$secret" | jq --raw-output 'keys[]')"
  if [[ -z "$keys" ]]; then
    echo "$secret$note: (no keys)"
  else
    echo "$secret$note ($(printf '%s\n' "$keys" | grep -c .) keys):"
    printf '%s\n' "$keys" | sed 's/^/  /'
  fi
}

cmd_env_list() {
  local secrets secret
  if [[ -n "$opt_project" ]]; then
    secrets="$(project_env_secrets "$opt_project")"
  else
    secrets="$(printf '%s\n' "$DEFAULT_ENV_SECRET" $(mounted_env_secrets))"
  fi
  for secret in $secrets; do
    print_secret_keys "$secret"
  done
  if ! printf '%s\n' "$secrets" | grep -qxF "$opt_secret"; then
    print_secret_keys "$opt_secret" " (not mounted)"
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
  write_env_secret "$data"
  log "Set $key in $opt_secret"
}

cmd_env_unset() {
  local data key
  data="$(secret_data "$opt_secret")"
  for key in "$@"; do
    data="$(jq --arg key "$key" 'del(.[$key])' <<<"$data")"
  done
  write_env_secret "$data"
  log "Removed $* from $opt_secret"
}

# Print the KEY=VALUE pairs of a .env file, one per NUL-terminated entry, and exit with an error at
# the first invalid line
# The values keep $HOME and ${HOME}: the project containers expand them when they load the secret.
read_env_file() {
  local file="$1"
  local line number=0 status
  while IFS= read -r line || [[ -n "$line" ]]; do
    number=$((number + 1))
    status=0
    parse_env_line "$line" || status=$?
    case "$status" in
      0) printf '%s=%s\0' "$env_line_name" "$env_line_value" ;;
      1) ;;
      *)
        if [[ "$line" == *=* ]]; then
          die "$file:$number: invalid environment variable name: ${line%%=*}"
        fi
        die "$file:$number: expected KEY=VALUE, found: $line"
        ;;
    esac
  done <"$file"
}

cmd_env_import() {
  ensure_work_dir
  local data='{}'
  if [[ "$opt_replace" == false ]]; then
    data="$(secret_data "$opt_secret")"
  fi
  local seen=" " file entry key value
  for file in "$@"; do
    [[ -f "$file" ]] || die "file not found: $file"
    read_env_file "$file" >"$work_dir/entries"
    while IFS= read -r -d '' entry; do
      key="${entry%%=*}"
      value="${entry#*=}"
      [[ "$seen" != *" $key "* ]] || die "$key is set by more than one of the imported files"
      seen+="$key "
      data="$(ENCODED="$(printf '%s' "$value" | base64_encode)" jq --arg key "$key" '.[$key] = env.ENCODED' <<<"$data")"
    done <"$work_dir/entries"
  done
  write_env_secret "$data"
  local keys=($seen)
  log "Imported ${#keys[@]} values into $opt_secret:"
  for key in "${keys[@]}"; do
    log "  $key"
  done
}

cmd_env_edit() {
  ensure_work_dir
  local data key value
  data="$(secret_data "$opt_secret")"
  for key in $(jq --raw-output 'keys[]' <<<"$data"); do
    value="$(jq --raw-output --arg key "$key" '.[$key]' <<<"$data" | base64 --decode)"
    [[ "$value" != *$'\n'* ]] || die "$key has a multi-line value: use \"$(env_set_command "$key")\" instead"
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
  write_env_secret "$edited"
  log "Updated $opt_secret"
}

# Print the command that sets a key of the managed secret
env_set_command() {
  local key="$1"
  if [[ -n "$opt_project" ]]; then
    echo "dev project env set --project $opt_project --key $key"
  elif [[ "$opt_secret" != "$DEFAULT_ENV_SECRET" ]]; then
    echo "dev namespace env set --secret $opt_secret --key $key"
  else
    echo "dev namespace env set --key $key"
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
  regenerate_all_project_deployments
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
  regenerate_all_project_deployments
}

# Check that exactly one --key is given
expect_one_key() {
  [[ ${#opt_keys[@]} -eq 1 ]] || usage_error "$command_key requires one --key <key>"
}

# Run an env action on the managed secret
# Usage: run_env_action <action> [<argument>...]
run_env_action() {
  local action="$1"
  shift
  case "$action" in
    list) expect_args 0 0; cmd_env_list ;;
    get) expect_args 0 0; expect_one_key; cmd_env_get "${opt_keys[0]}" ;;
    set) expect_args 0 0; expect_one_key; cmd_env_set "${opt_keys[0]}" ;;
    unset)
      expect_args 0 0
      [[ ${#opt_keys[@]} -gt 0 ]] || usage_error "$command_key requires --key <key>"
      cmd_env_unset "${opt_keys[@]}"
      ;;
    import) expect_args 1; cmd_env_import "$@" ;;
    edit) expect_args 0 0; cmd_env_edit ;;
    *) usage_error "Unknown command: $command_key" ;;
  esac
}

# Usage: cmd_namespace_env <action> [<argument>...]
cmd_namespace_env() {
  local action="$1"
  shift
  opt_secret="${opt_secret:-$DEFAULT_ENV_SECRET}"
  case "$action" in
    mount)
      expect_args 0 0; require_option "--existing-secret <name>" "$opt_existing_secret"
      cmd_env_mount "$opt_existing_secret"
      ;;
    unmount)
      expect_args 0 0; require_option "--existing-secret <name>" "$opt_existing_secret"
      cmd_env_unmount "$opt_existing_secret"
      ;;
    *) run_env_action "$action" "$@" ;;
  esac
}

# Usage: cmd_project_env <project> <action> [<argument>...]
cmd_project_env() {
  local name="$1"
  shift
  require_project "$name"
  opt_secret="$(project_secret "$name")"
  run_env_action "$@"
}

