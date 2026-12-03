# shellcheck shell=bash
# Tests of the environment that the dotfiles .zshenv and .zprofile load
# The .env lines and zsh commands in single quotes contain expansions for zsh, not for bash.
# shellcheck disable=SC2016

# Copy the startup files and their libraries into ./dotfiles, with empty zsh-env and zsh-path directories
setup_zshenv() {
  mkdir -p dotfiles/lib dotfiles/zsh-env dotfiles/zsh-path
  cp "$DOTFILES_PATH/.zshenv" "$DOTFILES_PATH/.zprofile" dotfiles/
  cp "$DOTFILES_PATH/lib/files.zsh" "$DOTFILES_PATH/lib/envfile.zsh" dotfiles/lib/
}

# Run zsh without startup files, source the copied .zshenv, and run a command
# Usage: run_zshenv [<zsh option>...] <command>
run_zshenv() {
  local command="${*: -1}"
  local options=("${@:1:$#-1}")
  env -u DOTFILES_ENV_DIRS -u DOTFILES_PATH HOME=/h PATH=/usr/bin:/bin ${ENV_OVERRIDES[@]+"${ENV_OVERRIDES[@]}"} \
    zsh -f ${options[@]+"${options[@]}"} -c "source dotfiles/.zshenv; $command"
}
ENV_OVERRIDES=()

test_zshenv_exports_dotfiles_path() {
  setup_zshenv
  assert_eq "$(pwd -P)/dotfiles" "$(run_zshenv 'print -r -- $DOTFILES_PATH')"
}

test_zshenv_env_files_read_home_and_dotfiles_path() {
  setup_zshenv
  printf 'A=$HOME/a\nB=${DOTFILES_PATH}/b\nC=x${USER}y\nD=$A-d\n' >dotfiles/zsh-env/a.env
  ENV_OVERRIDES=(USER=someone)
  assert_eq "/h/a $(pwd -P)/dotfiles/b xy /h/a-d" "$(run_zshenv 'print -r -- "$A $B $C $D"')"
}

test_zshenv_refuses_special_variables() {
  setup_zshenv
  printf 'IFS=x\nHOME=/x\npath=/x\nPATH=/x\nZDOTDIR=/z\n' >dotfiles/zsh-env/a.env
  assert_eq "/h /usr/bin:/bin /z" "$(run_zshenv 'print -r -- "$HOME $PATH $ZDOTDIR"')"
  local warnings
  warnings="$(run_zshenv -i 'true' 2>&1)"
  assert_contains "$warnings" "a.env:1: skipped IFS: the dotfiles cannot assign zsh special variables"
  assert_contains "$warnings" "a.env:3: skipped path: the dotfiles cannot assign zsh special variables"
}

test_zshenv_os_files() {
  setup_zshenv
  printf 'OS_ONLY=darwin\n' >dotfiles/zsh-env/os.darwin.env
  printf 'OS_ONLY=linux\n' >dotfiles/zsh-env/os.linux.env
  local os
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  assert_eq "$os" "$(run_zshenv 'print -r -- $OS_ONLY')"
}

test_zshenv_skips_unreadable_files() {
  setup_zshenv
  printf 'SECRET=x\n' >dotfiles/zsh-env/.secret.env
  printf 'PUBLIC=y\n' >dotfiles/zsh-env/public.env
  chmod 000 dotfiles/zsh-env/.secret.env
  assert_eq "unset y" "$(run_zshenv -i 'print -r -- "${SECRET-unset} $PUBLIC"' 2>&1)"
}

test_zshenv_warns_only_when_interactive() {
  setup_zshenv
  printf 'A=1\nNO_EQUALS\n' >dotfiles/zsh-env/a.env
  assert_eq "" "$(run_zshenv 'true' 2>&1)"
  assert_contains "$(run_zshenv -i 'true' 2>&1)" "a.env:2: skipped invalid line (expected NAME=value)"
}

test_zshenv_env_dirs() {
  setup_zshenv
  mkdir -p secrets startup
  printf '%s\n' '$HOME/secret' >secrets/SECRET
  printf 'from-secret' >secrets/OVERRIDDEN
  printf 'from-secret' >secrets/STARTUP_OVERRIDDEN
  printf 'x' >secrets/not-a-name
  printf 'x' >secrets/IFS
  printf 'from-startup' >startup/STARTUP_OVERRIDDEN
  printf 'OVERRIDDEN=from-env-file\n' >dotfiles/zsh-env/a.env
  ENV_OVERRIDES=(DOTFILES_ENV_DIRS="$PWD/secrets:$PWD/missing:$PWD/startup")
  assert_eq '$HOME/secret from-secret from-startup' \
    "$(run_zshenv 'print -r -- "$SECRET $OVERRIDDEN $STARTUP_OVERRIDDEN"')"
  assert_contains "$(run_zshenv -i 'true' 2>&1)" "secrets/IFS: skipped IFS: the dotfiles cannot assign zsh special variables"
}

test_zshenv_path_files() {
  setup_zshenv
  printf 'TOOL_DIR=/tool\n' >dotfiles/zsh-env/tool.env
  printf 'PATH="/first:$PATH"\nPATH="$PATH${TOOL_DIR:+:$TOOL_DIR}${MISSING:+:$MISSING}"\n' >dotfiles/zsh-path/a.env
  printf 'PATH="$DOTFILES_PATH/bin:$PATH"\nOTHER=x\n' >dotfiles/zsh-path/b.env
  assert_eq "$(pwd -P)/dotfiles/bin:/first:/usr/bin:/bin:/tool unset" \
    "$(run_zshenv 'print -r -- "$PATH ${OTHER-unset}"')"
  assert_contains "$(run_zshenv -i 'true' 2>&1)" "b.env:2: skipped OTHER: zsh-path files can assign only PATH"
}

test_zshenv_path_files_run_again_without_duplicates() {
  setup_zshenv
  printf 'PATH="/first:$PATH"\nPATH="$PATH:/last"\n' >dotfiles/zsh-path/a.env
  assert_eq "/first:/usr/bin:/bin:/last" \
    "$(run_zshenv 'PATH=/usr/bin:/bin:/first:/last; source dotfiles/.zprofile; print -r -- $PATH')"
}

test_zshenv_leaves_no_functions() {
  setup_zshenv
  assert_eq "" "$(run_zshenv 'print -l -- ${(k)functions[(I)(_|)(envfile|dotfiles)_*]}')"
}
