# shellcheck shell=bash
# Backups of the namespace (state files and secrets) and of projects

default_backup_path() {
  local subject="$1"
  echo "dev-backup-$subject-$(dns_label "$(resolve_context)")-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
}

check_backup_path() {
  local path="$1"
  if [[ -e "$path" && "$opt_overwrite" == false ]]; then
    die "$path already exists: use --overwrite to replace it"
  fi
}

# Write the archive directory to a gzipped tarball that only the user can read
# Usage: write_backup_archive <archive-dir> <path> <entry>...
write_backup_archive() {
  local archive_dir="$1"
  local path="$2"
  shift 2
  (
    umask 077
    if tar --version 2>/dev/null | grep -q bsdtar; then
      COPYFILE_DISABLE=1 tar --create --gzip --file "$work_dir/backup.tar.gz" --directory "$archive_dir" \
        --no-xattrs --no-acls --no-fflags --no-mac-metadata "$@"
    else
      tar --create --gzip --file "$work_dir/backup.tar.gz" --directory "$archive_dir" "$@"
    fi
  )
  mv "$work_dir/backup.tar.gz" "$path"
  log "Wrote $path"
  log "The file contains secret values in plain text"
}

# Extract a backup into a directory and check its manifest
# Usage: read_backup_archive <path> <directory> <kind>
read_backup_archive() {
  local path="$1"
  local dir="$2"
  local kind="$3"
  [[ -f "$path" ]] || die "file not found: $path"
  mkdir -p "$dir"
  tar --extract --gzip --file "$path" --directory "$dir" || die "$path is not a backup"
  [[ -f "$dir/manifest.json" ]] || die "$path is not a backup"
  local version backup_kind
  version="$(jq --raw-output '.formatVersion' "$dir/manifest.json")" || die "$path has an invalid manifest"
  [[ "$version" == "$BACKUP_FORMAT_VERSION" ]] || die "$path has format version $version, expected $BACKUP_FORMAT_VERSION"
  backup_kind="$(jq --raw-output '.kind' "$dir/manifest.json")"
  [[ "$backup_kind" == "$kind" ]] || die "$path is a $backup_kind backup, expected a $kind backup"
  local file
  for file in "$dir"/secrets/*.json; do
    [[ -e "$file" ]] || continue
    jq --exit-status 'type == "object"' "$file" >/dev/null || die "$path has an invalid secret: ${file##*/}"
  done
}

# ---------------------------------------------------------------------------
# Namespace backup
# ---------------------------------------------------------------------------

# Print the names of the secrets that a namespace backup contains, one per line
backup_secret_names() {
  local secret
  printf '%s\n' "$DEFAULT_ENV_SECRET" "$PLUGINS_SECRET"
  for secret in $(mounted_env_secrets); do
    echo "$secret"
  done
}

cmd_namespace_backup_create() {
  local path="${1:-$(default_backup_path "$namespace")}"
  check_backup_path "$path"
  resource_exists persistentvolumeclaim "$STATE_PVC" || die "namespace $namespace has no state volume"
  ensure_work_dir
  local archive_dir="$work_dir/archive"
  mkdir -p "$archive_dir/secrets" "$archive_dir/state"

  local secret
  while IFS= read -r secret; do
    if resource_exists secret "$secret"; then
      log "Saving secret $secret"
      secret_data "$secret" >"$archive_dir/secrets/$secret.json"
    fi
  done < <(backup_secret_names)

  jq --null-input \
    --argjson version "$BACKUP_FORMAT_VERSION" \
    --arg namespace "$namespace" \
    --arg context "$(resolve_context)" \
    --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg env_secrets "$(mounted_env_secrets)" \
    --argjson ca_certs "$(ca_certs_backup_entries)" \
    '{
      formatVersion: $version,
      kind: "namespace",
      namespace: $namespace,
      context: $context,
      createdAt: $created,
      envSecrets: ($env_secrets | split(" ") | map(select(. != ""))),
      caCerts: $ca_certs
    }' >"$archive_dir/manifest.json"

  local source snapshot
  open_state_endpoint source
  snapshot="$(local_endpoint "$archive_dir/state")"
  plan_state_sync handoff "$source" "$snapshot" "namespace backup"
  engine_apply_side right "$snapshot"
  write_backup_archive "$archive_dir" "$path" manifest.json state secrets
}

cmd_namespace_backup_restore() {
  local path="$1"
  ensure_work_dir
  local archive_dir="$work_dir/archive"
  read_backup_archive "$path" "$archive_dir" namespace
  [[ -d "$archive_dir/state" ]] || die "$path has no state files"
  local ca_certs
  ca_certs="$(jq --compact-output '.caCerts' "$archive_dir/manifest.json")"
  check_backup_ca_certs "$ca_certs" "$path"

  local running
  running="$(running_projects | xargs)"
  if [[ -n "$running" && "$opt_force" == false ]]; then
    die "project containers run ($running): stop them, or use --force to stop them and start them again after the restore"
  fi

  local target
  open_state_endpoint target
  plan_state_sync handoff "$(local_endpoint "$archive_dir/state")" "$target" "namespace restore"
  confirm_deletion "This will replace the state files, the namespace secrets and the CA certificates of $namespace"

  local name
  for name in $running; do
    stop_project_container "$name"
  done

  engine_apply_side right "$target"

  local secret
  while IFS= read -r secret; do
    if [[ -f "$archive_dir/secrets/$secret.json" ]]; then
      log "Restoring secret $secret"
      write_secret_data "$secret" "$(cat "$archive_dir/secrets/$secret.json")"
    elif [[ "$secret" == "$DEFAULT_ENV_SECRET" || "$secret" == "$PLUGINS_SECRET" ]]; then
      kube delete secret "$secret" --ignore-not-found >/dev/null
    fi
  done < <(jq --raw-output '.envSecrets[]' "$archive_dir/manifest.json"; printf '%s\n' "$DEFAULT_ENV_SECRET" "$PLUGINS_SECRET")
  set_setting env-secrets "$(jq --raw-output '.envSecrets | join(" ")' "$archive_dir/manifest.json")"
  log "Restoring the CA certificates"
  restore_ca_certs "$ca_certs"
  save_settings
  regenerate_all_project_deployments
  log "Restored $path"

  for name in $running; do
    log "Starting the project container of $name again"
    apply_project_deployment "$name" 1
    wait_for_project_startup "$name"
  done
}

# ---------------------------------------------------------------------------
# Project backup
# ---------------------------------------------------------------------------

cmd_project_backup_create() {
  local name="$1"
  validate_project_name "$name"
  local path="${2:-$(default_backup_path "$name")}"
  check_backup_path "$path"
  init_refusals
  ensure_work_dir
  read_project_source "$name" "$(current_side)"
  check_refusals backup
  record_source_manifests

  local archive_dir="$work_dir/archive"
  mkdir -p "$archive_dir/files"
  printf '%s\n' "$source_document" >"$archive_dir/project.yaml"
  printf '%s\n' "$source_secret" >"$archive_dir/secret.json"
  printf '%s\n' "$source_ssh_identity" >"$archive_dir/ssh-identity.json"
  printf '%s\n' "$source_ssh_authorized_keys" >"$archive_dir/ssh-authorized-keys.json"
  cp "$work_dir/manifests" "$archive_dir/manifests"
  jq --null-input \
    --argjson version "$BACKUP_FORMAT_VERSION" \
    --arg project "$name" \
    --arg namespace "$namespace" \
    --arg context "$(resolve_context)" \
    --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg size "$source_size" \
    '{formatVersion: $version, kind: "project", project: $project, namespace: $namespace, context: $context, createdAt: $created, storage: $size}' \
    >"$archive_dir/manifest.json"

  mkdir -p "$archive_dir/state"
  local snapshot state_snapshot files_engine
  snapshot="$(local_endpoint "$archive_dir/files")"
  state_snapshot="$(local_endpoint "$archive_dir/state")"
  call_with_lines engine_run handoff "$source_endpoint" "$snapshot" project "$source_files" \
    -- checkout_vcs_args "$source_definition"
  engine_print_plan
  files_engine="$engine_dir"
  engine_run handoff "$(project_state_endpoint "$source_endpoint")" "$state_snapshot" project-state "$source_state"
  engine_print_plan
  engine_print_total "$files_engine" "$engine_dir"
  engine_apply_side right "$state_snapshot"
  engine_dir="$files_engine"
  engine_apply_side right "$snapshot"
  write_backup_archive "$archive_dir" "$path" manifest.json project.yaml secret.json ssh-identity.json ssh-authorized-keys.json manifests files state
}

# Refuse a restore under another name than the project name in the backup
check_restore_name() {
  local name="$1"
  local backup_name="$2"
  [[ "$name" != "$backup_name" ]] || return 0
  add_refusal rename "the backup is of project $backup_name: $name shares its SSH identity and its project secret"
}

cmd_project_backup_restore() {
  local name="$1"
  local path="$2"
  validate_project_name "$name"
  init_refusals
  ensure_work_dir
  local archive_dir="$work_dir/archive"
  read_backup_archive "$path" "$archive_dir" project
  local file
  for file in project.yaml secret.json ssh-identity.json ssh-authorized-keys.json manifests; do
    [[ -f "$archive_dir/$file" ]] || die "$path has no $file"
  done
  for file in secret.json ssh-identity.json ssh-authorized-keys.json; do
    jq --exit-status 'type == "object"' "$archive_dir/$file" >/dev/null || die "$path has an invalid $file"
  done
  jq --exit-status 'has("id") and has("id.pub")' "$archive_dir/ssh-identity.json" >/dev/null \
    || die "$path has no SSH identity"
  mkdir -p "$archive_dir/files" "$archive_dir/state"
  read_source_document "$(cat "$archive_dir/project.yaml")" "$name in $path"
  source_secret="$(cat "$archive_dir/secret.json")"
  source_ssh_identity="$(cat "$archive_dir/ssh-identity.json")"
  source_ssh_authorized_keys="$(cat "$archive_dir/ssh-authorized-keys.json")"
  source_size="$(jq --raw-output '.storage' "$archive_dir/manifest.json")"
  cp "$archive_dir/manifests" "$work_dir/manifests"

  check_restore_name "$name" "$(jq --raw-output '.project' "$archive_dir/manifest.json")"
  check_project_target "$name"
  check_refusals restore
  if project_exists "$name"; then
    confirm_deletion "This will replace the config, the secret and the synced files of project $name in namespace $namespace"
  fi
  engine_left_plain=true
  write_project_target "$name" "$(local_endpoint "$archive_dir/files")" "$(local_endpoint "$archive_dir/state")" restore
  log "Restored project $name from $path"
}
