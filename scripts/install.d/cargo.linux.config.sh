# Link cargo builds with mold, which is much faster than the default GNU ld
# The linker setting of a target takes a single program and no arguments, so it points at the cc-mold wrapper,
# which runs cc with -fuse-ld=mold.
# Do not select mold with rustflags here: global rustflags would make cargo ignore the build.rustflags of projects.

merge_toml "${CARGO_HOME:-$HOME/.cargo}/config.toml" <(
  printf '[target.%s-unknown-linux-gnu]\nlinker = "%s"\n' "$(uname -m)" "$DOTFILES_PATH/bin/cc-mold"
)
