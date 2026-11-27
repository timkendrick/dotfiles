# shellcheck shell=bash
# Environment loader of the dev containers: .env lines and mounted env secrets
# container/entrypoint and container/hook source this file. dev prepends it to the pod script.
#
# A .env line is KEY=value, KEY="value" or KEY='value'. Blank lines and lines that start with # are
# ignored. One pair of quotes around the whole value is removed. $HOME and ${HOME} expand anywhere
# in the value, also in secret values.

# Parse one line of a .env file into env_line_name and env_line_value, without expansion
# Return 0 for an entry, 1 for a blank or comment line, and 2 for an invalid line.
parse_env_line() {
  local line="$1"
  [[ -n "${line//[[:space:]]/}" && "$line" != \#* ]] || return 1
  [[ "$line" == *=* ]] || return 2
  env_line_name="${line%%=*}"
  env_line_value="${line#*=}"
  [[ "$env_line_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  if [[ ${#env_line_value} -ge 2 && ("$env_line_value" == \"*\" || "$env_line_value" == \'*\') ]]; then
    env_line_value="${env_line_value:1:${#env_line_value}-2}"
  fi
}

# Set env_expanded_value to a value with $HOME and ${HOME} replaced by the home directory
# $HOME expands only if the next character cannot continue a variable name, so $HOMEDIR stays.
expand_env_value() {
  local rest="$1" result=""
  while [[ "$rest" == *'$'* ]]; do
    result+="${rest%%\$*}"
    rest="${rest#*\$}"
    if [[ "$rest" == '{HOME}'* ]]; then
      result+="$HOME"
      rest="${rest:6}"
    elif [[ "$rest" == HOME* && ! "${rest:4:1}" =~ [A-Za-z0-9_] ]]; then
      result+="$HOME"
      rest="${rest:4}"
    else
      result+='$'
    fi
  done
  env_expanded_value="$result$rest"
}

# Export one env var per file of a directory, named after the file
# Files whose names are not valid env var names, and files that cannot be read, are skipped.
load_env_dir() {
  local dir="$1"
  local file name value
  [[ -n "$dir" && -d "$dir" ]] || return 0
  for file in "$dir"/*; do
    [[ -f "$file" ]] || continue
    name="${file##*/}"
    [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    value="$(cat "$file" 2>/dev/null)" || continue
    expand_env_value "$value"
    export "$name=$env_expanded_value"
  done
}

# Export the env vars of the mounted env secrets: one subdirectory per secret, one file per env var
load_env_dirs() {
  local mount_dir="$1"
  local dir
  [[ -n "$mount_dir" && -d "$mount_dir" ]] || return 0
  for dir in "$mount_dir"/*/; do
    load_env_dir "${dir%/}"
  done
}
