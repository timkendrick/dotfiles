#!/usr/bin/env bash
# Pod-side commands of "dev"
# dev sends this script with each "kubectl exec" (bash -c <script> dev-pod <command> <args>), so the
# pod runs the same version as the local machine. The tests run it locally.
# dev prepends lib/dev/env_loader.sh to this script.
# Records use RS (\036) as the record separator and US (\037) as the field separator.
set -euo pipefail

RS=$'\036'
US=$'\037'
ADAPTERS_PATH="${DEV_ADAPTERS_PATH:-/opt/dotfiles/config/dev/vcs-adapters}"
# Nobody can confirm a host key prompt in a helper pod
export GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o StrictHostKeyChecking=accept-new}"

usage() {
  cat <<EOF
Usage: dev-pod <command> <arguments>

Pod-side commands of dev. Paths are relative to <root> unless noted otherwise.

Commands:
  adapter <vcs> <subcommand> <argument>...
                                Run a VCS adapter
  detect <root> <path>          Print the names of the adapters that detect <path>, one per line
  path-state <root> <path>      Print "missing", "empty" or "nonempty"
  remove <root> <path>          Delete <path> and everything below it
  clone <root> <path> <vcs> <url> <options>
                                Clone a checkout. A checkout at "." can go into a non-empty root.
                                <options> is the JSON options object of the adapter.
  remove-root-checkout <root> <vcs>
                                Delete the tracked files and the VCS data of each worktree of the
                                checkout at ".", and the directories that become empty
  worktrees <root> [<checkout> <vcs>]...
                                Print "<checkout> US <worktree> US inside|outside RS" for each
                                worktree of each existing checkout. Worktrees inside <root> are
                                relative to <root>, others are absolute.
  checks <root> [<checkout> <vcs> <url>]...
                                Print "<checkout> US <kind> US <severity> US <detail> RS" for each
                                finding of each existing checkout
  option-checks <root> [<checkout> <vcs> <url> <options>]...
                                Print "<checkout> US <kind> US <severity> US <detail> RS" for each
                                difference between the options and the repository config of each
                                existing checkout
  manifests <root> [<checkout> <vcs> <url>]...
                                Print "<checkout> US <manifest> RS" for each existing checkout
  ensure-checkout <root> <path> <vcs> <url> <options>
                                Clone a checkout if it is missing or empty. Print "<path> RS" if it
                                was cloned.
  remote-manifest <root> <checkout> <vcs> <url> <options>
                                Print "<checkout> US <manifest> RS", with the manifest of the target
                                branch of the remote
  check-restore <root> [<checkout> <vcs> <url>]...
                                Read "<checkout> US <manifest> RS" records on stdin. Print
                                "<checkout> US <kind> US <severity> US <detail> RS" for each finding
                                of a restore of each existing checkout from its manifest.
  restore <root> [<checkout> <vcs> <url> <options>]...
                                Read "<checkout> US <manifest> RS" records on stdin. Clone missing
                                checkouts, and restore each checkout from its manifest. Print the
                                changed worktrees as "<worktree> RS".
  run-hooks <root> <trigger> <project-hook> [<worktree> <command>]...
                                Run each command in its worktree, then the project hook in <root>
  scan-state <root> <dir>...    Print the paths of the files below the given directories
  scan-project <root> [<checkout> <vcs>]...
                                Print the paths of the files of the project root that no checkout
                                tracks, and the worktrees
  records <root>                Read paths as RS-terminated records on stdin, and print the file
                                records of the paths that exist
  read <root>                   Read paths as RS-terminated records on stdin, and write a tar
                                archive of these files to stdout
  write <root>                  Extract a tar archive from stdin
  delete <root>                 Read paths as RS-terminated records on stdin, and delete them
  lost-files <home> <marker> <excluded>...
                                Print the files below <home> that are newer than <marker>, except
                                below the excluded absolute paths
  -h, --help                    Show this help message and exit

scan-state and scan-project print "P US <path> RS" records for files and symlinks. scan-project
also prints "W US <checkout> US <worktree> RS" records. File records of records are
"F US <type> US <mode> US <size> US <hash> US <path> RS", where <type> is "f" or "l", and <hash> is
the SHA-256 of the file content or of the symlink target.
EOF
}

log() {
  echo "[dev-pod] $*" >&2
}

die() {
  log "Error: $*"
  exit 1
}

adapter() {
  local vcs="$1"
  shift
  [[ -x "$ADAPTERS_PATH/$vcs" ]] || die "unknown VCS adapter: $vcs"
  "$ADAPTERS_PATH/$vcs" "$@"
}

# Run a VCS adapter, write its output to a new temporary file, and store the file path in a variable
# Usage: capture_adapter <variable> <vcs> <subcommand> [<argument>...]
capture_adapter() {
  local variable="$1"
  shift
  local file
  file="$(mktemp)"
  if ! adapter "$@" >"$file"; then
    rm -f "$file"
    die "VCS adapter $1 failed: $2"
  fi
  printf -v "$variable" '%s' "$file"
}

real_dir() {
  (cd "$1" && pwd -P)
}

cmd_detect() {
  local root="$1"
  local path="$root/$2"
  [[ -d "$path" ]] || die "$2 is not a directory"
  local adapter_path
  for adapter_path in "$ADAPTERS_PATH"/*; do
    [[ -x "$adapter_path" ]] || continue
    if "$adapter_path" detect "$path" >/dev/null 2>&1; then
      echo "${adapter_path##*/}"
    fi
  done
}

cmd_path_state() {
  local path="$1/$2"
  if [[ ! -e "$path" && ! -L "$path" ]]; then
    echo missing
  elif [[ -d "$path" && -z "$(ls -A "$path")" ]]; then
    echo empty
  else
    echo nonempty
  fi
}

cmd_remove() {
  rm -rf "${1:?}/${2:?}"
}

is_repository() {
  local vcs="$1"
  local path="$2"
  [[ -d "$path" ]] && adapter "$vcs" detect "$path" >/dev/null 2>&1
}

# Clone a checkout. A checkout at "." is cloned into a temporary directory in <root>, and its entries
# then move into <root>. The clone refuses if an entry has the name of an existing file.
cmd_clone() {
  local root="$1"
  local path="$2"
  local vcs="$3"
  local url="$4"
  local options="$5"
  if [[ "$path" != . ]]; then
    mkdir -p "$(dirname "$root/$path")"
    rmdir "$root/$path" 2>/dev/null || true
    adapter "$vcs" clone "$url" "$root/$path" "$options"
    return
  fi
  mkdir -p "$root"
  local temporary
  temporary="$(mktemp -d "$root/.dev-clone-XXXXXX")"
  if ! adapter "$vcs" clone "$url" "$temporary" "$options"; then
    rm -rf "$temporary"
    die "cannot clone $url"
  fi
  local entries=() clashes=() entry name
  for entry in "$temporary"/* "$temporary"/.[!.]* "$temporary"/..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    name="${entry##*/}"
    entries+=("$name")
    if [[ -e "$root/$name" || -L "$root/$name" ]]; then
      clashes+=("$name")
    fi
  done
  if [[ ${#clashes[@]} -gt 0 ]]; then
    rm -rf "$temporary"
    die "the project root already has files that the repository contains: ${clashes[*]}"
  fi
  for name in ${entries[@]+"${entries[@]}"}; do
    mv "$temporary/$name" "$root/$name"
  done
  rmdir "$temporary"
}

# Delete the tracked files and the VCS data of each worktree of the checkout at ".", and the
# directories that become empty. Worktrees nested in other worktrees go first.
cmd_remove_root_checkout() {
  local root="$1"
  local vcs="$2"
  local real_root worktrees=() worktree output
  real_root="$(real_dir "$root")"
  capture_adapter output "$vcs" worktrees "$root"
  while IFS= read -r worktree; do
    worktrees+=("$worktree")
  done < <(tr '\0' '\n' <"$output" | awk '{ print length($0) "\t" $0 }' | sort -rn | cut -f2-)
  rm -f "$output"
  local entry file directories
  for worktree in ${worktrees[@]+"${worktrees[@]}"}; do
    [[ "$worktree" == "$real_root" || "$worktree" == "$real_root"/* ]] || continue
    directories="$(mktemp)"
    capture_adapter output "$vcs" files "$worktree"
    while IFS= read -r -d '' entry; do
      [[ "$entry" == T* ]] || continue
      file="$worktree/${entry#T}"
      [[ -f "$file" || -L "$file" ]] || continue
      rm -f "$file"
      dirname "$file" >>"$directories"
    done <"$output"
    rm -f "$output"
    rm -rf "$worktree/.git" "$worktree/.jj"
    [[ "$worktree" == "$real_root" ]] || echo "$worktree" >>"$directories"
    local directory
    while IFS= read -r directory; do
      while [[ "$directory" == "$real_root"/* ]] && rmdir "$directory" 2>/dev/null; do
        directory="$(dirname "$directory")"
      done
    done < <(sort -ru "$directories")
    rm -f "$directories"
  done
}

# Run a function for each checkout triple or pair of the arguments
# Usage: for_checkouts <fields-per-checkout> <function> <root> <argument>...
for_checkouts() {
  local fields="$1"
  local function="$2"
  local root="$3"
  shift 3
  [[ $(($# % fields)) -eq 0 ]] || die "invalid checkout arguments"
  while [[ $# -gt 0 ]]; do
    if is_repository "$2" "$root/$1"; then
      "$function" "$root" "${@:1:$fields}"
    fi
    shift "$fields"
  done
}

print_worktrees() {
  local root="$1"
  local checkout="$2"
  local vcs="$3"
  local real_root worktree output
  real_root="$(real_dir "$root")"
  capture_adapter output "$vcs" worktrees "$root/$checkout"
  while IFS= read -r -d '' worktree; do
    if [[ "$worktree" == "$real_root" ]]; then
      printf '%s%s%s%s%s%s' "$checkout" "$US" . "$US" inside "$RS"
    elif [[ "$worktree" == "$real_root"/* ]]; then
      printf '%s%s%s%s%s%s' "$checkout" "$US" "${worktree#"$real_root"/}" "$US" inside "$RS"
    else
      printf '%s%s%s%s%s%s' "$checkout" "$US" "$worktree" "$US" outside "$RS"
    fi
  done <"$output"
  rm -f "$output"
}

cmd_worktrees() {
  for_checkouts 2 print_worktrees "$@"
}

# Print the tab-separated findings of an adapter as "<checkout> US <kind> US <severity> US <detail> RS"
# Usage: print_findings <checkout> <vcs> <subcommand> [<argument>...]
print_findings() {
  local checkout="$1"
  shift
  local kind severity detail output
  capture_adapter output "$@"
  while IFS=$'\t' read -r kind severity detail; do
    [[ -n "$kind" ]] || continue
    printf '%s%s%s%s%s%s%s%s' "$checkout" "$US" "$kind" "$US" "$severity" "$US" "$detail" "$RS"
  done <"$output"
  rm -f "$output"
}

print_checks() {
  local root="$1"
  local checkout="$2"
  local vcs="$3"
  local url="$4"
  print_findings "$checkout" "$vcs" check "$root/$checkout" "$url"
}

cmd_checks() {
  for_checkouts 3 print_checks "$@"
}

print_option_checks() {
  local root="$1"
  local checkout="$2"
  local vcs="$3"
  local url="$4"
  local options="$5"
  print_findings "$checkout" "$vcs" check-options "$root/$checkout" "$url" "$options"
}

cmd_option_checks() {
  for_checkouts 4 print_option_checks "$@"
}

print_manifest() {
  local root="$1"
  local checkout="$2"
  local vcs="$3"
  local url="$4"
  local manifest
  manifest="$(adapter "$vcs" manifest "$root/$checkout" "$url")" || die "VCS adapter $vcs failed: manifest"
  printf '%s%s%s%s' "$checkout" "$US" "$manifest" "$RS"
}

cmd_manifests() {
  for_checkouts 3 print_manifest "$@"
}

# Clone a checkout if it is missing or empty, and print "<path> RS" if it was cloned
cmd_ensure_checkout() {
  local root="$1"
  local path="$2"
  local vcs="$3"
  local url="$4"
  local options="$5"
  is_repository "$vcs" "$root/$path" && return 0
  [[ "$path" == . || "$(cmd_path_state "$root" "$path")" != nonempty ]] \
    || die "$path is not empty and is not a $vcs repository"
  log "Cloning $path"
  cmd_clone "$root" "$path" "$vcs" "$url" "$options"
  printf '%s%s' "$path" "$RS"
}

cmd_remote_manifest() {
  local root="$1"
  local checkout="$2"
  local vcs="$3"
  local url="$4"
  local options="$5"
  local manifest
  manifest="$(adapter "$vcs" remote-manifest "$root/$checkout" "$url" "$options")" || die "VCS adapter $vcs failed: remote-manifest"
  printf '%s%s%s%s' "$checkout" "$US" "$manifest" "$RS"
}

# Read "<checkout> US <manifest> RS" records on stdin into <dir>/<checkout>/manifest files
read_manifests() {
  local dir="$1"
  local record checkout
  while IFS= read -r -d "$RS" record; do
    checkout="${record%%"$US"*}"
    mkdir -p "$dir/$checkout"
    printf '%s\n' "${record#*"$US"}" >"$dir/$checkout/manifest"
  done
}

cmd_check_restore() {
  local root="$1"
  shift
  [[ $(($# % 3)) -eq 0 ]] || die "invalid checkout arguments"
  local manifests
  manifests="$(mktemp -d)"
  read_manifests "$manifests"
  while [[ $# -gt 0 ]]; do
    local checkout="$1" vcs="$2" url="$3"
    shift 3
    if [[ -f "$manifests/$checkout/manifest" ]] && is_repository "$vcs" "$root/$checkout"; then
      print_findings "$checkout" "$vcs" check-restore "$root/$checkout" "$url" "$manifests/$checkout/manifest"
    fi
  done
  rm -rf "$manifests"
}

cmd_restore() {
  local root="$1"
  shift
  [[ $(($# % 4)) -eq 0 ]] || die "invalid checkout arguments"
  local manifests
  manifests="$(mktemp -d)"
  read_manifests "$manifests"
  local real_root
  mkdir -p "$root"
  real_root="$(real_dir "$root")"
  while [[ $# -gt 0 ]]; do
    local path="$1" vcs="$2" url="$3" options="$4"
    shift 4
    [[ -f "$manifests/$path/manifest" ]] || continue
    cmd_ensure_checkout "$root" "$path" "$vcs" "$url" "$options"
    log "Restoring $path"
    local worktree output
    capture_adapter output "$vcs" restore "$root/$path" "$url" "$manifests/$path/manifest" "$options"
    while IFS= read -r -d '' worktree; do
      if [[ "$worktree" == "$real_root" ]]; then
        printf '.%s' "$RS"
      elif [[ "$worktree" == "$real_root"/* ]]; then
        printf '%s%s' "${worktree#"$real_root"/}" "$RS"
      fi
    done <"$output"
    rm -f "$output"
  done
  rm -rf "$manifests"
}

cmd_run_hooks() {
  local root="$1"
  local trigger="$2"
  local project_hook="$3"
  shift 3
  [[ $(($# % 2)) -eq 0 ]] || die "invalid hook arguments"
  load_env_dirs "${DOTFILES_ENV_MOUNT_DIR:-}"
  export DEV_HOOK_TRIGGER="$trigger"
  while [[ $# -gt 0 ]]; do
    log "Running the sync hook in $1: $2"
    (cd "$root/$1" && bash -c "$2") >&2 || die "the sync hook failed in $1"
    shift 2
  done
  if [[ -n "$project_hook" ]]; then
    log "Running the project sync hook: $project_hook"
    (cd "$root" && bash -c "$project_hook") >&2 || die "the project sync hook failed"
  fi
}

# Print the file records of the files below the given directories, relative to <root>
# Reads NUL-terminated paths relative to <root> on stdin.
print_file_records() {
  local root="$1"
  local metadata hashes
  metadata="$(mktemp)"
  hashes="$(mktemp)"
  local list
  list="$(mktemp)"
  cat >"$list"
  if [[ ! -s "$list" ]]; then
    rm -f "$metadata" "$hashes" "$list"
    return
  fi
  (
    cd "$root"
    if find . -maxdepth 0 -printf '' 2>/dev/null; then
      xargs -0 stat --printf "%F$US%a$US%s$US%n$RS" <"$list" >"$metadata"
    else
      xargs -0 stat -f "%HT$US%Lp$US%z$US%N$RS" <"$list" >"$metadata"
    fi
    # Hash regular files only. Symlinks get the hash of their target text below.
    while IFS= read -r -d '' path; do
      [[ -L "$path" || ! -f "$path" ]] || printf '%s\0' "$path"
    done <"$list" | xargs -0 sha256sum -z 2>/dev/null >"$hashes" || true
    while IFS= read -r -d '' path; do
      if [[ -L "$path" ]]; then
        printf '%s  %s\0' "$(printf '%s' "$(readlink "$path")" | sha256sum | cut -c1-64)" "$path"
      fi
    done <"$list" >>"$hashes"
  )
  tr '\0' "$RS" <"$hashes" >"$hashes.records"
  LC_ALL=C awk -v RS="$RS" -v FS="$US" -v hashes="$hashes.records" '
    BEGIN {
      while ((getline record < hashes) > 0) hash[substr(record, 67)] = substr(record, 1, 64)
    }
    {
      # BSD stat ends each entry with a line break
      sub(/^\n/, "")
      type = $1
      if (type ~ /^(regular|Regular)/) type = "f"
      else if (type ~ /^(symbolic|Symbolic)/) type = "l"
      else next
      path = $4
      sub(/^\.\//, "", path)
      printf "F%s%s%s%s%s%s%s%s%s%s%s", FS, type, FS, $2, FS, $3, FS, hash[$4], FS, path, RS
    }
  ' "$metadata"
  rm -f "$metadata" "$hashes" "$hashes.records" "$list"
}

# Exit with an error if a path below the directories has a separator character
check_separators() {
  local found
  found="$(find "$@" \( -name "*$RS*" -o -name "*$US*" \) -print -quit 2>/dev/null || true)"
  [[ -z "$found" ]] || die "unsupported file name (control character): $found"
}

cmd_scan_state() {
  local root="$1"
  shift
  local dirs=() dir
  for dir in "$@"; do
    [[ -d "$root/$dir" ]] && dirs+=("./$dir")
  done
  [[ ${#dirs[@]} -gt 0 ]] || return 0
  (cd "$root" && check_separators "${dirs[@]}")
  (cd "$root" && find "${dirs[@]}" \( -type f -o -type l \) -print0) | print_path_records
}

# Print "P US <path> RS" records for NUL-terminated paths on stdin, without a leading "./"
print_path_records() {
  tr '\0' "$RS" | LC_ALL=C awk -v RS="$RS" -v US="$US" '{ sub(/^\.\//, ""); printf "P%s%s%s", US, $0, RS }'
}

cmd_records() {
  local root="$1"
  local path
  while IFS= read -r -d "$RS" path; do
    if [[ -e "$root/$path" || -L "$root/$path" ]]; then
      printf './%s\0' "$path"
    fi
  done | print_file_records "$root"
}

cmd_scan_project() {
  local root="$1"
  shift
  [[ $(($# % 2)) -eq 0 ]] || die "invalid checkout arguments"
  [[ -d "$root" ]] || return 0
  (cd "$root" && check_separators .)
  local tracked worktrees
  tracked="$(mktemp)"
  worktrees="$(mktemp)"
  cmd_worktrees "$root" "$@" >"$worktrees"
  local record checkout worktree location vcs
  while IFS= read -r -d "$RS" record; do
    checkout="${record%%"$US"*}"
    worktree="${record#*"$US"}"
    location="${worktree#*"$US"}"
    worktree="${worktree%"$US"*}"
    [[ "$location" == inside ]] || continue
    printf 'W%s%s%s%s%s' "$US" "$checkout" "$US" "$worktree" "$RS"
    vcs=""
    local index=1
    while [[ $index -le $# ]]; do
      if [[ "${!index}" == "$checkout" ]]; then
        local next=$((index + 1))
        vcs="${!next}"
      fi
      index=$((index + 2))
    done
    local entry output
    capture_adapter output "$vcs" files "$root/$worktree"
    while IFS= read -r -d '' entry; do
      if [[ "$entry" == T* ]]; then
        if [[ "$worktree" == . ]]; then
          printf "%s$RS" "${entry#T}"
        else
          printf "%s/%s$RS" "$worktree" "${entry#T}"
        fi
      fi
    done <"$output" >>"$tracked"
    rm -f "$output"
  done <"$worktrees"
  (
    cd "$root"
    find . \( -name .git -o -name .jj \) -prune -o \( -type f -o -type l \) -print0
  ) | tr '\0' "$RS" | LC_ALL=C awk -v RS="$RS" -v US="$US" -v tracked="$tracked" '
    BEGIN { while ((getline line < tracked) > 0) known[line] = 1 }
    { path = substr($0, 3); if (!(path in known)) printf "P%s%s%s", US, path, RS }
  '
  rm -f "$tracked" "$worktrees"
}

cmd_read() {
  local root="$1"
  tr "$RS" '\0' | tar --create --file - --directory "$root" --no-recursion --null --files-from -
}

cmd_write() {
  local root="$1"
  mkdir -p "$root"
  tar --extract --file - --directory "$root" --no-same-owner --preserve-permissions
}

cmd_delete() {
  local root="$1"
  local path
  while IFS= read -r -d "$RS" path; do
    rm -f "$root/$path"
  done
}

cmd_lost_files() {
  local home="$1"
  local marker="$2"
  shift 2
  local prune=() path
  for path in "$@"; do
    prune+=(-path "$path" -prune -o)
  done
  find "$home" -xdev ${prune[@]+"${prune[@]}"} \( -type f -o -type l \) -newer "$marker" -print
}

[[ $# -ge 1 ]] || { usage >&2; exit 1; }
command="$1"
shift
case "$command" in
  -h|--help) usage ;;
  adapter) adapter "$@" ;;
  detect) cmd_detect "$@" ;;
  path-state) cmd_path_state "$@" ;;
  remove) cmd_remove "$@" ;;
  clone) cmd_clone "$@" ;;
  remove-root-checkout) cmd_remove_root_checkout "$@" ;;
  worktrees) cmd_worktrees "$@" ;;
  checks) cmd_checks "$@" ;;
  option-checks) cmd_option_checks "$@" ;;
  manifests) cmd_manifests "$@" ;;
  ensure-checkout) cmd_ensure_checkout "$@" ;;
  remote-manifest) cmd_remote_manifest "$@" ;;
  check-restore) cmd_check_restore "$@" ;;
  restore) cmd_restore "$@" ;;
  run-hooks) cmd_run_hooks "$@" ;;
  scan-state) cmd_scan_state "$@" ;;
  scan-project) cmd_scan_project "$@" ;;
  records) cmd_records "$@" ;;
  read) cmd_read "$@" ;;
  write) cmd_write "$@" ;;
  delete) cmd_delete "$@" ;;
  lost-files) cmd_lost_files "$@" ;;
  *) log "Unknown command: $command"; usage >&2; exit 1 ;;
esac
