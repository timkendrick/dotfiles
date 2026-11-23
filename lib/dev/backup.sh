# shellcheck shell=bash
# Backup and restore

# Start a pod that mounts the home directory volume, for tar to read and write it
# The pod runs as root, so that tar can keep the owners of the files.
start_backup_helper() {
  kube delete pod "$BACKUP_HELPER_POD" --ignore-not-found --wait >/dev/null
  jq --null-input \
    --arg name "$BACKUP_HELPER_POD" \
    --arg image "$BACKUP_HELPER_IMAGE" \
    --arg node "$(setting node)" \
    --arg node_label "$NODE_HOSTNAME_LABEL" \
    --arg claim "$HOME_PVC" \
    --arg mount "$BACKUP_HOME_MOUNT" \
    '{
      apiVersion: "v1",
      kind: "Pod",
      metadata: {name: $name, labels: {"app.kubernetes.io/part-of": "dev"}},
      spec: {
        nodeSelector: {($node_label): $node},
        restartPolicy: "Never",
        terminationGracePeriodSeconds: 0,
        containers: [{
          name: "backup",
          image: $image,
          command: ["sleep", "infinity"],
          securityContext: {runAsUser: 0},
          volumeMounts: [{name: "home", mountPath: $mount}]
        }],
        volumes: [{name: "home", persistentVolumeClaim: {claimName: $claim}}]
      }
    }' | kube apply --filename - >/dev/null
  log "Waiting for the backup helper pod"
  kube wait --for=condition=Ready "pod/$BACKUP_HELPER_POD" --timeout=5m >/dev/null
}

remove_backup_helper() {
  kube delete pod "$BACKUP_HELPER_POD" --ignore-not-found --wait=false >/dev/null 2>&1 || true
}

cleanup_backup() {
  remove_backup_helper
  rm -rf "$work_dir"
}

# Print the names of the secrets that a backup contains, one per line
backup_secret_names() {
  local mounted
  read -r -a mounted <<<"$(mounted_env_secrets)"
  printf '%s\n' "$DEFAULT_ENV_SECRET" "$PLUGINS_SECRET" ${mounted[@]+"${mounted[@]}"}
}

default_backup_path() {
  echo "dev-backup-$namespace-$(dns_label "$(resolve_context)")-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
}

cmd_backup_create() {
  local path="${1:-$(default_backup_path)}"
  if [[ -e "$path" && "$opt_overwrite" == false ]]; then
    die "$path already exists: use --overwrite to replace it"
  fi
  resource_exists persistentvolumeclaim "$HOME_PVC" || die "namespace $namespace has no home directory"
  if resource_exists deployment dev && [[ "$opt_force" == false ]]; then
    die "the dev container is running: run \"dev stop\" first, or use --force to back up the running dev container"
  fi
  resolve_placement

  work_dir="$(mktemp -d)"
  trap cleanup_backup EXIT
  chmod 700 "$work_dir"
  local archive_dir="$work_dir/archive"
  mkdir -p "$archive_dir/secrets"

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
    '{
      formatVersion: $version,
      namespace: $namespace,
      context: $context,
      createdAt: $created,
      envSecrets: ($env_secrets | split(" ") | map(select(. != "")))
    }' >"$archive_dir/manifest.json"

  start_backup_helper
  log "Saving the home directory"
  # GNU tar exits with status 1 when files change while it reads them
  local tar_status=0
  kube exec "$BACKUP_HELPER_POD" --container backup -- \
    tar --create --file - --directory "$BACKUP_HOME_MOUNT" --xattrs --acls --numeric-owner . \
    >"$archive_dir/home.tar" || tar_status=$?
  case "$tar_status" in
    0) ;;
    1) log "Warning: some files changed while tar read them" ;;
    *) die "tar failed to read the home directory" ;;
  esac
  remove_backup_helper

  (
    umask 077
    tar --create --gzip --file "$work_dir/backup.tar.gz" --directory "$archive_dir" manifest.json home.tar secrets
  )
  mv "$work_dir/backup.tar.gz" "$path"
  log "Wrote $path"
  log "The file contains the secret values in plain text"
}

# Extract a backup into a directory and check its contents
read_backup() {
  local path="$1"
  local dir="$2"
  [[ -f "$path" ]] || die "file not found: $path"
  tar --extract --gzip --file "$path" --directory "$dir" || die "$path is not a backup"
  [[ -f "$dir/manifest.json" && -f "$dir/home.tar" && -d "$dir/secrets" ]] || die "$path is not a backup"
  local version
  version="$(jq --raw-output '.formatVersion' "$dir/manifest.json")" || die "$path has an invalid manifest"
  [[ "$version" == "$BACKUP_FORMAT_VERSION" ]] || die "$path has format version $version, expected $BACKUP_FORMAT_VERSION"
  tar --list --file "$dir/home.tar" >/dev/null || die "$path has a damaged home directory archive"
  local file
  for file in "$dir"/secrets/*.json; do
    [[ -e "$file" ]] || continue
    jq --exit-status 'type == "object"' "$file" >/dev/null || die "$path has an invalid secret: ${file##*/}"
  done
}

# Create an empty home directory volume
create_home_volume() {
  kube apply --filename "$K8S_BASE_PATH/workspace/home.yaml" >/dev/null
  kube label persistentvolumeclaim "$HOME_PVC" --overwrite \
    "app.kubernetes.io/part-of=dev" "app.kubernetes.io/component=workspace" >/dev/null
}

cmd_backup_restore() {
  local path="$1"
  work_dir="$(mktemp -d)"
  trap cleanup_backup EXIT
  chmod 700 "$work_dir"
  local archive_dir="$work_dir/archive"
  mkdir -p "$archive_dir"
  read_backup "$path" "$archive_dir"

  local was_running=false
  if resource_exists deployment dev; then
    [[ "$opt_force" == true ]] \
      || die "the dev container is running: run \"dev stop\" first, or use --force to stop it and start it again after the restore"
    was_running=true
  fi
  resolve_placement

  confirm_deletion "This will permanently replace the home directory and the env and plugin secrets of namespace $namespace"
  ensure_namespace
  remove_user_data
  save_settings

  create_home_volume
  start_backup_helper
  log "Restoring the home directory"
  kube exec --stdin "$BACKUP_HELPER_POD" --container backup -- \
    tar --extract --file - --directory "$BACKUP_HOME_MOUNT" \
    --xattrs --xattrs-include='*' --acls --numeric-owner --same-permissions \
    <"$archive_dir/home.tar" || die "tar failed to write the home directory"
  remove_backup_helper

  local file secret
  for file in "$archive_dir"/secrets/*.json; do
    [[ -e "$file" ]] || continue
    secret="${file##*/}"
    secret="${secret%.json}"
    log "Restoring secret $secret"
    write_secret_data "$secret" "$(cat "$file")"
  done
  set_setting env-secrets "$(jq --raw-output '.envSecrets | join(" ")' "$archive_dir/manifest.json")"
  save_settings
  log "Restored $path"

  if [[ "$was_running" == true ]]; then
    cmd_start
  else
    log "Run \"dev start\" to start the dev container"
  fi
}

cmd_backup() {
  [[ ${#positionals[@]} -ge 1 ]] || { usage >&2; exit 1; }
  local action="${positionals[0]}"
  local args=("${positionals[@]:1}")
  case "$action" in
    create) [[ ${#args[@]} -le 1 ]] || { usage >&2; exit 1; }; cmd_backup_create ${args[@]+"${args[@]}"} ;;
    restore) [[ ${#args[@]} -eq 1 ]] || { usage >&2; exit 1; }; cmd_backup_restore "${args[0]}" ;;
    *) log "Unknown backup subcommand: $action"; usage >&2; exit 1 ;;
  esac
}

