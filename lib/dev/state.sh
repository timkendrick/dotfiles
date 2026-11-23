# shellcheck shell=bash
# State config and state commands

# Print the persisted subdirectories of ~/.local/state, one per line
# They are the top-level directories of the state config.
persisted_state_dirs() {
  [[ -d "$STATE_CONFIG_PATH" ]] || return 0
  local entry name
  for entry in "$STATE_CONFIG_PATH"/*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    name="${entry##*/}"
    [[ "$name" != *[\*\?\[]* ]] || die "state config: $name: top-level names must be literal"
    [[ -d "$entry" && ! -L "$entry" ]] || die "state config: $name: top-level entries must be directories"
    echo "$name"
  done
}
