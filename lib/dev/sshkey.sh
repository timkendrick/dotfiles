# shellcheck shell=bash
# Outbound SSH identity of the project containers and helper pods

# Exit with an error if the identity exists and --force is not given
check_ssh_identity_replaceable() {
  if resource_exists secret "$SSH_IDENTITY_SECRET" && [[ "$opt_force" == false ]]; then
    die "$SSH_IDENTITY_SECRET already exists: use --force to replace it"
  fi
}

# Store a private and a public key file in the identity secret
write_ssh_identity() {
  local private_key="$1"
  local public_key="$2"
  local data
  data="$(jq --null-input \
    --arg private "$(base64_encode <"$private_key")" \
    --arg public "$(base64_encode <"$public_key")" \
    '{id: $private, "id.pub": $public}')"
  write_secret_data "$SSH_IDENTITY_SECRET" "$data"
}

log_ssh_identity_hint() {
  log "Add the public key to the git hosts (e.g. as a GitLab or GitHub SSH key)."
  log "Running project containers use the key after \"dev project restart <name>\"."
}

cmd_ssh_key_generate() {
  check_ssh_identity_replaceable
  ensure_namespace
  ensure_work_dir
  ssh-keygen -q -t ed25519 -N '' -C "dev@$namespace.$(dns_label "$(resolve_context)")" -f "$work_dir/id" </dev/null
  write_ssh_identity "$work_dir/id" "$work_dir/id.pub"
  log "Stored a new key in $SSH_IDENTITY_SECRET"
  cat "$work_dir/id.pub"
  log_ssh_identity_hint
}

cmd_ssh_key_set() {
  local path="$1"
  [[ -f "$path" ]] || die "file not found: $path"
  check_ssh_identity_replaceable
  ensure_namespace
  ensure_work_dir
  ssh-keygen -y -P '' -f "$path" >"$work_dir/id.pub" 2>/dev/null \
    || die "$path is not a private key without a passphrase"
  write_ssh_identity "$path" "$work_dir/id.pub"
  log "Stored $path in $SSH_IDENTITY_SECRET"
  log_ssh_identity_hint
}

cmd_ssh_key_show() {
  resource_exists secret "$SSH_IDENTITY_SECRET" || die "$SSH_IDENTITY_SECRET does not exist: run \"dev ssh-key generate\""
  secret_data "$SSH_IDENTITY_SECRET" | jq --raw-output '."id.pub" // empty' | base64 --decode
}
