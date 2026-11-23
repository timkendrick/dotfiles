# shellcheck shell=bash
# Install plugins

# Print the names of the plugin files in the plugins secret, one per line
plugin_file_names() {
  secret_data "$PLUGINS_SECRET" | jq --raw-output 'keys[]'
}

log_plugins_restart_hint() {
  log "The dev container runs the plugins when it next starts"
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

cmd_plugins() {
  [[ ${#positionals[@]} -ge 1 ]] || { usage >&2; exit 1; }
  local action="${positionals[0]}"
  local args=("${positionals[@]:1}")
  case "$action" in
    sync) [[ ${#args[@]} -ge 1 ]] || die "plugins sync requires at least one file"; cmd_plugins_sync "${args[@]}" ;;
    list) [[ ${#args[@]} -eq 0 ]] || { usage >&2; exit 1; }; cmd_plugins_list ;;
    reset) [[ ${#args[@]} -eq 0 ]] || { usage >&2; exit 1; }; cmd_plugins_reset ;;
    *) log "Unknown plugins subcommand: $action"; usage >&2; exit 1 ;;
  esac
}

