# shellcheck shell=bash
# Install plugins

# Print the names of the plugin files in the plugins secret, one per line
plugin_file_names() {
  secret_data "$PLUGINS_SECRET" | jq --raw-output 'keys[]'
}

log_plugins_restart_hint() {
  log "The project containers run the plugins when they next start"
}

cmd_plugins_sync() {
  local data='{}' names=() path name
  for path in "$@"; do
    [[ -f "$path" ]] || die "file not found: $path"
    name="${path##*/}"
    [[ "$name" =~ ^[-._A-Za-z0-9]+\.(env|packages|config)\.sh$ ]] \
      || die "$path: expected a filename like [.][NN-]<name>[.<os>].<kind>.sh"
    [[ " ${names[*]-} " != *" $name "* ]] || die "more than one file is named $name"
    names+=("$name")
    data="$(ENCODED="$(base64_encode <"$path")" jq --arg key "$name" '.[$key] = env.ENCODED' <<<"$data")"
  done
  write_secret_data "$PLUGINS_SECRET" "$data"
  log "Synced ${#names[@]} plugin files into $PLUGINS_SECRET:"
  for name in "${names[@]}"; do
    log "  $name"
  done
  log_plugins_restart_hint
}

cmd_plugins_list() {
  if ! resource_exists secret "$PLUGINS_SECRET"; then
    log "$PLUGINS_SECRET does not exist"
    return
  fi
  plugin_file_names
}

cmd_plugins_reset() {
  if ! resource_exists secret "$PLUGINS_SECRET"; then
    log "$PLUGINS_SECRET does not exist"
    return
  fi
  kube delete secret "$PLUGINS_SECRET" >/dev/null
  log "Removed $PLUGINS_SECRET"
  log_plugins_restart_hint
}

# Usage: cmd_namespace_config_plugins <action> [<argument>...]
cmd_namespace_config_plugins() {
  local action="$1"
  shift
  case "$action" in
    sync) expect_args 1; cmd_plugins_sync "$@" ;;
    list) expect_args 0 0; cmd_plugins_list ;;
    reset) expect_args 0 0; cmd_plugins_reset ;;
    *) usage_error "Unknown command: $command_key" ;;
  esac
}

