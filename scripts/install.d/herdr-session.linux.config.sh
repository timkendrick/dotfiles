# Keep the herdr session files in ~/.local/state/herdr, so that a project state entry can persist them
# herdr saves the session layout next to its config in ~/.config/herdr, and follows symlinks when it saves.

HERDR_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/herdr"

for herdr_session_dir in session-snapshots session-backups; do
  if [[ ! -d "$HERDR_STATE_DIR/$herdr_session_dir" ]]; then
    run mkdir -p "$HERDR_STATE_DIR/$herdr_session_dir"
  fi
  link_path "$HERDR_STATE_DIR/$herdr_session_dir" "$HOME/.config/herdr/$herdr_session_dir"
done
for herdr_session_file in session.json session-history.json; do
  link_path "$HERDR_STATE_DIR/$herdr_session_file" "$HOME/.config/herdr/$herdr_session_file"
done
