# shellcheck shell=bash
# Constants of the dev command. DOTFILES_PATH must be set.

DEV_SCRIPT_PATH="$DOTFILES_PATH/bin/dev"
LIB_PATH="$DOTFILES_PATH/lib/dev"
K8S_BASE_PATH="$DOTFILES_PATH/container/k8s"
DOCKERFILE_PATH="container/Dockerfile"
STRATEGIES_PATH="$DOTFILES_PATH/config/dev/merge-strategies"
ADAPTERS_PATH="$DOTFILES_PATH/config/dev/vcs-adapters"
STATE_CONFIG_PATH="$DOTFILES_PATH/config/dev/state"
# Path of the dotfiles in the dev container image
IMAGE_DOTFILES_PATH="/opt/dotfiles"
SETTINGS_CONFIGMAP="dev-settings"
DEFAULT_ENV_SECRET="dev-env"
PLUGINS_SECRET="dev-plugins"
# ConfigMap of the CA certificates that the project containers trust, as <name>.crt keys
CA_CERTS_CONFIGMAP="dev-ca-certificates"
DEFAULT_CA_CERT_KEY="ca.crt"
STATE_PVC="dev-state"
STATE_PVC_SIZE="128Mi"
STATE_HELPER_POD="dev-state-helper"
STATE_HELPER_MOUNT="/state"
PROJECT_PREFIX="dev-project-"
# Subdirectories of the project volume: the project root, and the project state directories
PROJECT_FILES_SUBPATH="files"
PROJECT_STATE_SUBPATH="state"
# Mount path of the whole project volume in the init container of the project pods
PROJECT_VOLUME_MOUNT="/mnt/dev-project"
PROJECT_LABEL="dev.project"
# Pod annotation that the env commands update, so that the kubelet refreshes the mounted env Secrets
ENV_UPDATED_ANNOTATION="dev.env-updated"
# Service account of the project containers, which the cluster access setting binds to a role
PROJECT_SERVICE_ACCOUNT="dev-project"
# ClusterRoles that the cluster access levels "namespace" and "cluster" bind
NAMESPACE_ACCESS_ROLE="admin"
CLUSTER_ACCESS_ROLE="cluster-admin"
CONFIRMATION_TIMEOUT=10
BACKUP_FORMAT_VERSION=7
ENV_MOUNT_DIR="/run/secrets/env"
DEFAULT_REGISTRY_PORT=5000
# Engine "host" stores the dev image of a namespace as <prefix><namespace>:<tag> in the node's Docker daemon
NODE_IMAGE_PREFIX="dev-"
DOCKER_RELAY_POD="dev-docker-relay"
# Port of the relay pod that serves the node's Docker daemon, inside the pod network namespace only
DOCKER_RELAY_PORT=2375
REGISTRY_CONFIG_PATH="/etc/distribution/config.yml"
SSHD_PORT=2222
# Directory of ~/.local/state in which container/entrypoint keeps the sshd host key
SSHD_STATE_DIR_NAME="dev"
# Written by the container entrypoint after the setup. Newer files in the home directory are lost on restart.
SETUP_COMPLETE_MARKER="/tmp/dev-setup-complete"
# Written by container/hook with the exit status of the startup hook of the project
STARTUP_HOOK_STATUS_FILE="/tmp/dev-startup-hook-status"
PART_OF_LABEL="app.kubernetes.io/part-of=dev"
NODE_HOSTNAME_LABEL="kubernetes.io/hostname"
# Local directory of the sockets that serve the macOS clipboard to the dev container over SSH
CLIPBOARD_DIR="$HOME/.cache/dev/clipboard"
# Paths of the forwarded clipboard sockets in the dev container (container/bin/pbcopy and container/bin/pbpaste use them)
CLIPBOARD_REMOTE_PREFIX="/tmp/dev-clipboard"
