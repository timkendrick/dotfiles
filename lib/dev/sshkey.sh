# shellcheck shell=bash
# SSH keys of the projects

# ---------------------------------------------------------------------------
# Outbound identity
# ---------------------------------------------------------------------------

# Print the public key of the SSH identity of a project, or nothing if it has none
project_ssh_identity_public_key() {
  secret_data "$(project_ssh_identity_secret "$1")" | jq --raw-output '."id.pub" // empty' | base64 --decode
}

require_project_ssh_identity() {
  local name="$1"
  resource_exists secret "$(project_ssh_identity_secret "$name")" \
    || die "project $name has no SSH identity: run \"dev project ssh-identity rotate --project $name\""
}

# Store a private and a public key file in the SSH identity secret of a project
write_project_ssh_identity() {
  local name="$1"
  local private_key="$2"
  local public_key="$3"
  local data
  data="$(jq --null-input \
    --arg private "$(base64_encode <"$private_key")" \
    --arg public "$(base64_encode <"$public_key")" \
    '{id: $private, "id.pub": $public}')"
  write_secret_data "$(project_ssh_identity_secret "$name")" "$data" "$PROJECT_LABEL=$name"
}

# Generate a new SSH identity for a project in a private temporary directory, and store it
generate_project_ssh_identity() {
  local name="$1"
  ensure_work_dir
  local key_dir
  key_dir="$(mktemp -d "$work_dir/ssh-identity.XXXXXX")"
  ssh-keygen -q -t ed25519 -N '' -C "dev@$name" -f "$key_dir/id" </dev/null
  write_project_ssh_identity "$name" "$key_dir/id" "$key_dir/id.pub"
  rm -rf "$key_dir"
}

# Print the new public key of a project identity, and the hints to update the git hosts
# Usage: log_new_ssh_identity <name> [<old-public-key>]
log_new_ssh_identity() {
  local name="$1"
  local old_key="${2:-}"
  if [[ -n "$old_key" ]]; then
    log "Remove the old public key of $name from remote git hosts:"
    log "  $old_key"
  fi
  log "Add the public key of $name to remote git hosts:"
  project_ssh_identity_public_key "$name"
}

cmd_project_ssh_identity_rotate() {
  local name="$1"
  require_project "$name"
  local old_key
  old_key="$(project_ssh_identity_public_key "$name")"
  generate_project_ssh_identity "$name"
  log "Stored a new SSH identity for project $name"
  log_new_ssh_identity "$name" "$old_key"
  log "Running project containers use the new key after \"dev project restart --project $name\"."
}

cmd_project_ssh_identity_set() {
  local name="$1"
  local path="$2"
  require_project "$name"
  [[ -f "$path" ]] || die "file not found: $path"
  ensure_work_dir
  local key_dir
  key_dir="$(mktemp -d "$work_dir/ssh-identity.XXXXXX")"
  ssh-keygen -y -P '' -f "$path" >"$key_dir/id.pub" 2>/dev/null \
    || die "$path is not a private key without a passphrase"
  local old_key
  old_key="$(project_ssh_identity_public_key "$name")"
  write_project_ssh_identity "$name" "$path" "$key_dir/id.pub"
  rm -rf "$key_dir"
  log "Stored $path as the SSH identity of project $name"
  log_new_ssh_identity "$name" "$old_key"
  log "Running project containers use the new key after \"dev project restart --project $name\"."
}

cmd_project_ssh_identity_show() {
  local name="$1"
  require_project "$name"
  local key
  key="$(project_ssh_identity_public_key "$name")"
  [[ -n "$key" ]] || die "project $name has no SSH identity: run \"dev project ssh-identity rotate --project $name\""
  printf '%s\n' "$key"
}

# ---------------------------------------------------------------------------
# Authorized keys
# ---------------------------------------------------------------------------

# Print the path of the default local SSH public key, if one exists
default_ssh_public_key() {
  local algorithm path
  # Default identity files of OpenSSH, in its order of preference
  for algorithm in ed25519 ed25519_sk ecdsa ecdsa_sk rsa; do
    path="$HOME/.ssh/id_$algorithm.pub"
    if [[ -f "$path" ]]; then
      echo "$path"
      return
    fi
  done
}

# Print the public key in a file that contains exactly one public key
read_public_key_file() {
  local path="$1"
  [[ -f "$path" ]] || die "file not found: $path"
  local lines
  lines="$(grep -Ev '^[[:space:]]*(#|$)' "$path" || true)"
  [[ -n "$lines" && "$lines" != *$'\n'* ]] || die "$path must contain exactly one public key"
  printf '%s\n' "$lines" | ssh-keygen -l -f - >/dev/null 2>&1 || die "$path is not a public key"
  printf '%s\n' "$lines"
}

# Print the fingerprint, the type and the comment of each public key on stdin, as tab-separated lines
public_key_fingerprints() {
  ssh-keygen -l -f - | awk '{
    type = $NF
    gsub(/[()]/, "", type)
    comment = ""
    for (i = 3; i < NF; i++) comment = comment (i > 3 ? " " : "") $i
    printf "%s\t%s\t%s\n", $2, type, comment
  }'
}

public_key_fingerprint() {
  printf '%s\n' "$1" | public_key_fingerprints | cut -f1
}

# Print the keys except the key with a fingerprint, one per line
# Returns 1 if no key has the fingerprint.
# Usage: authorized_keys_without <keys> <fingerprint>
authorized_keys_without() {
  local keys="$1"
  local fingerprint="$2"
  local line found=false
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    if [[ "$(public_key_fingerprint "$line")" == "$fingerprint" ]]; then
      found=true
    else
      printf '%s\n' "$line"
    fi
  done <<<"$keys"
  [[ "$found" == true ]]
}

# Return 0 if one of the keys has a fingerprint
# Usage: authorized_keys_contain <keys> <fingerprint>
authorized_keys_contain() {
  local keys="$1"
  local fingerprint="$2"
  [[ -n "$keys" ]] || return 1
  printf '%s\n' "$keys" | public_key_fingerprints | cut -f1 | grep -qxF "$fingerprint"
}

# Print the authorized keys of a project, one per line
project_authorized_keys() {
  secret_data "$(project_ssh_authorized_keys_secret "$1")" | jq --raw-output '.authorized_keys // empty' | base64 --decode
}

# Store the authorized keys of a project
# Usage: write_project_authorized_keys <name> <keys>
write_project_authorized_keys() {
  local name="$1"
  local keys="$2"
  [[ -z "$keys" ]] || keys+=$'\n'
  local data
  data="$(jq --null-input --arg keys "$(printf '%s' "$keys" | base64_encode)" '{authorized_keys: $keys}')"
  write_secret_data "$(project_ssh_authorized_keys_secret "$name")" "$data" "$PROJECT_LABEL=$name"
}

log_authorized_keys_restart_hint() {
  log "Running project containers use the change after \"dev project restart --project $1\"."
}

cmd_project_ssh_authorized_key_add() {
  local name="$1"
  local path="$2"
  require_project "$name"
  local key fingerprint keys
  key="$(read_public_key_file "$path")"
  fingerprint="$(public_key_fingerprint "$key")"
  keys="$(project_authorized_keys "$name")"
  if authorized_keys_contain "$keys" "$fingerprint"; then
    log "Already authorized: $fingerprint"
    return
  fi
  local newline=$'\n'
  write_project_authorized_keys "$name" "${keys:+$keys$newline}$key"
  log "Authorized $fingerprint for SSH logins to project $name"
  log_authorized_keys_restart_hint "$name"
}

cmd_project_ssh_authorized_key_remove() {
  local name="$1"
  local fingerprint="$2"
  require_project "$name"
  local keys remaining
  keys="$(project_authorized_keys "$name")"
  remaining="$(authorized_keys_without "$keys" "$fingerprint")" \
    || die "project $name has no authorized key $fingerprint (see \"dev project ssh-authorized-key list --project $name\")"
  write_project_authorized_keys "$name" "$remaining"
  log "Removed $fingerprint from the authorized keys of project $name"
  if [[ -z "$remaining" ]]; then
    warn "project $name has no authorized keys: SSH logins fail until you add a key"
  fi
  log_authorized_keys_restart_hint "$name"
}

cmd_project_ssh_authorized_key_list() {
  local name="$1"
  require_project "$name"
  local keys
  keys="$(project_authorized_keys "$name")"
  if [[ -z "$keys" ]]; then
    log "Project $name has no authorized keys"
    return
  fi
  printf '%s\n' "$keys" | public_key_fingerprints | column -t -s $'\t'
}
