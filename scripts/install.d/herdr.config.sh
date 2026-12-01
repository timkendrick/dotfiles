# Link the herdr configuration

link_config_dir --depth 0 "$DOTFILES_PATH/config/herdr" "$HOME/.config/herdr"

# Install the herdr integrations that report agent state, and update outdated ones
# herdr requires the config directory of each agent, so create it first.
if ! command -v herdr >/dev/null; then
  log "Skipping herdr integrations: herdr is not installed"
  return
fi
herdr_integration_status="$(herdr integration status)"
install_herdr_integration() {
  local target="$1"
  local config_dir="$2"
  if grep -q "^$target: current " <<<"$herdr_integration_status"; then
    log "Already installed: herdr $target integration"
    return
  fi
  if [[ ! -d "$config_dir" ]]; then
    run mkdir -p "$config_dir"
  fi
  run herdr integration install "$target"
}
install_herdr_integration pi "$HOME/.pi/agent/extensions"
install_herdr_integration claude "$HOME/.claude"
