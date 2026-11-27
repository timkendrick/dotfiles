# shellcheck shell=bash
# Tests of the .env format: the dotfiles .zshenv and lib/dev/env_loader.sh must read it the same way

# A .env file with every case of the format, and the values that it sets with HOME=/h
env_format_fixture() {
  cat <<'EOF'
# comment
PLAIN=value
DOUBLE="two words"
SINGLE='single $HOME'
BRACED=${HOME}/a
BARE=$HOME/b
LONGER_NAME=$HOMEDIR/c
AT_END=x$HOME
OTHER_VAR=a$b
EMPTY=
LONE_QUOTE="
MISMATCHED="a'
EQUALS=a=b
SPACES=  padded  

export EXPORTED=1
NO_EQUALS
1BAD=x
EOF
}

env_format_expected() {
  cat <<'EOF'
PLAIN=value
DOUBLE=two words
SINGLE=single /h
BRACED=/h/a
BARE=/h/b
LONGER_NAME=$HOMEDIR/c
AT_END=x/h
OTHER_VAR=a$b
EMPTY=
LONE_QUOTE="
MISMATCHED="a'
EQUALS=a=b
SPACES=  padded  
EOF
}

ENV_FORMAT_NAMES=(PLAIN DOUBLE SINGLE BRACED BARE LONGER_NAME AT_END OTHER_VAR EMPTY LONE_QUOTE MISMATCHED EQUALS SPACES)

# Copy the dotfiles .zshenv into ./dotfiles, next to a zsh-env directory
setup_zshenv() {
  mkdir -p dotfiles/zsh-env
  cp "$DOTFILES_PATH/.zshenv" dotfiles/.zshenv
}

# Run zsh without startup files, source the copied .zshenv, and run a command
# Usage: run_zshenv [<zsh option>...] <command>
run_zshenv() {
  local command="${*: -1}"
  local options=("${@:1:$#-1}")
  env -u DOTFILES_ENV_MOUNT_DIR -u DEV_STARTUP_ENV_DIR HOME=/h ${ENV_OVERRIDES[@]+"${ENV_OVERRIDES[@]}"} \
    zsh -f ${options[@]+"${options[@]}"} -c "source dotfiles/.zshenv; $command"
}
ENV_OVERRIDES=()

# Print NAME=value for each name of the format fixture, from a zsh that loaded the fixture
print_zshenv_values() {
  # shellcheck disable=SC2016
  run_zshenv 'for name in '"${ENV_FORMAT_NAMES[*]}"'; do print -r -- "$name=${(P)name}"; done'
}

test_env_loader_zshenv_format() {
  setup_zshenv
  env_format_fixture >dotfiles/zsh-env/fixture.env
  assert_eq "$(env_format_expected)" "$(print_zshenv_values 2>&1)"
  assert_eq "" "$(run_zshenv 'print -r -- ${EXPORTED-unset}${NO_EQUALS-}' 2>&1 | grep -v unset)"
}

test_env_loader_import_format() {
  env_format_fixture | grep -v -e '^export ' -e '^NO_EQUALS$' -e '^1BAD=' >fixture.env
  local entry values=""
  while IFS= read -r -d '' entry; do
    HOME=/h expand_env_value "${entry#*=}"
    values+="${entry%%=*}=$env_expanded_value"$'\n'
  done < <(read_env_file fixture.env)
  assert_eq "$(env_format_expected)" "${values%$'\n'}"
}

test_env_loader_import_refuses_invalid_lines() {
  printf 'A=1\nexport B=2\n' >a.env
  assert_contains "$( (read_env_file a.env) 2>&1)" "a.env:2: invalid environment variable name: export B"
  printf 'A=1\n\nNO_EQUALS\n' >b.env
  assert_contains "$( (read_env_file b.env) 2>&1)" "b.env:3: expected KEY=VALUE, found: NO_EQUALS"
}

# Write a mounted secret with one env var per file
write_secret_dir() {
  mkdir -p secrets/s1 startup
  printf '%s\n' '$HOME/secret' >secrets/s1/SECRET
  printf 'from-secret' >secrets/s1/OVERRIDDEN
  printf 'from-secret' >secrets/s1/STARTUP_OVERRIDDEN
  printf 'x' >secrets/s1/not-a-name
  printf 'from-startup' >startup/STARTUP_OVERRIDDEN
}

test_env_loader_secret_dirs_zshenv() {
  setup_zshenv
  write_secret_dir
  printf 'OVERRIDDEN=from-env-file\nSTARTUP_OVERRIDDEN=from-env-file\n' >dotfiles/zsh-env/a.env
  ENV_OVERRIDES=(DOTFILES_ENV_MOUNT_DIR="$PWD/secrets" DEV_STARTUP_ENV_DIR="$PWD/startup")
  # shellcheck disable=SC2016
  assert_eq "/h/secret from-secret from-startup" \
    "$(run_zshenv 'print -r -- "$SECRET $OVERRIDDEN $STARTUP_OVERRIDDEN"')"
}

test_env_loader_secret_dirs_dev() {
  write_secret_dir
  (
    HOME=/h
    load_env_dirs "$PWD/secrets"
    load_env_dir "$PWD/startup"
    assert_eq "/h/secret from-secret from-startup" "$SECRET $OVERRIDDEN $STARTUP_OVERRIDDEN"
  )
}

test_env_loader_zshenv_overrides_and_filters() {
  setup_zshenv
  printf 'VISUAL=nvim\n' >dotfiles/zsh-env/editor.env
  printf 'OS_ONLY=darwin\n' >dotfiles/zsh-env/os.darwin.env
  printf 'OS_ONLY=linux\n' >dotfiles/zsh-env/os.linux.env
  ENV_OVERRIDES=(VISUAL=vim)
  local os
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  # shellcheck disable=SC2016
  assert_eq "nvim $os" "$(run_zshenv 'print -r -- "$VISUAL $OS_ONLY"')"
}

test_env_loader_zshenv_skips_unreadable_files() {
  setup_zshenv
  printf 'SECRET=x\n' >dotfiles/zsh-env/.secret.env
  printf 'PUBLIC=y\n' >dotfiles/zsh-env/public.env
  chmod 000 dotfiles/zsh-env/.secret.env
  # shellcheck disable=SC2016
  assert_eq "unset y" "$(run_zshenv 'print -r -- "${SECRET-unset} $PUBLIC"' 2>&1)"
}

test_env_loader_zshenv_warns_only_when_interactive() {
  setup_zshenv
  printf 'A=1\nNO_EQUALS\n' >dotfiles/zsh-env/a.env
  assert_eq "" "$(run_zshenv 'true' 2>&1)"
  assert_contains "$(run_zshenv -i 'true' 2>&1)" "a.env:2: skipped invalid line"
}

test_env_loader_zshenv_leaves_no_functions() {
  setup_zshenv
  assert_eq "" "$(run_zshenv 'print -l -- ${(k)functions[(I)_dotfiles_env_*]}')"
}
