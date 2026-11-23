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
    || die "project $name has no SSH identity: run \"dev project ssh-identity rotate $name\""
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
  log "Running project containers use the new key after \"dev project restart $name\"."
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
  log "Running project containers use the new key after \"dev project restart $name\"."
}

cmd_project_ssh_identity_show() {
  local name="$1"
  require_project "$name"
  local key
  key="$(project_ssh_identity_public_key "$name")"
  [[ -n "$key" ]] || die "project $name has no SSH identity: run \"dev project ssh-identity rotate $name\""
  printf '%s\n' "$key"
}
