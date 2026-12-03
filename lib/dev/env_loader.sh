# shellcheck shell=bash
# Environment loader of the dev containers
# container/entrypoint and container/hook source this file. dev prepends it to the pod script.

# Export one env var per file of a directory, named after the file, with the file content as the value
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
    export "$name=$value"
  done
}

# Export the env vars of the directories in DEV_ENV_DIRS (colon-separated), in order
# A later directory overrides an earlier one.
load_dev_env() {
  local dirs=() dir
  IFS=: read -r -a dirs <<<"${DEV_ENV_DIRS:-}"
  for dir in ${dirs[@]+"${dirs[@]}"}; do
    load_env_dir "$dir"
  done
}
