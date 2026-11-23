# Move the mise shims directory to the front of PATH, so that later plugin files run the tools that mise installs through their shims

mise_shims_path="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/shims"
if [[ -d "$mise_shims_path" ]]; then
  mise_path=":$PATH:"
  while [[ "$mise_path" == *":$mise_shims_path:"* ]]; do
    mise_path="${mise_path//":$mise_shims_path:"/:}"
  done
  mise_path="${mise_path#:}"
  mise_path="${mise_path%:}"
  export PATH="$mise_shims_path${mise_path:+:$mise_path}"
fi
unset mise_shims_path mise_path
