# Dev container

The `dev` command runs the dotfiles in a Linux container in a Kubernetes cluster. The dev container has:

- the same shell, editor and agent configuration as the Mac
- the same `mise` tool versions as the Mac
- a persistent home directory
- an SSH server, for terminal and VS Code Remote-SSH sessions
- a BuildKit sidecar, for image builds inside the dev container

`dev` uses the current `kubectl` configuration. Use `--kubeconfig` and `--context` to select another cluster.

Each user gets a namespace named after the user (e.g. `tkendrick`). Use `--namespace` to select another namespace.

## Usage

Build the image in the cluster, then start the dev container:

```bash
dev build --node <node>
dev start
```

Pass `--node` on the first build only. It is required only when the cluster has more than one node. All the pods run on this node. Later commands read the node from the namespace settings.

`dev build` removes the BuildKit builder pod after the build. Use `--retain-builder` to keep it for debugging, for example to read its logs with `dev logs --container buildkitd`.

Open a shell in the dev container:

```bash
dev shell
```

`dev start` also adds an SSH host named `<namespace>.<context>.k8s` (e.g. `tkendrick.colima-k8s.k8s`):

```bash
ssh tkendrick.colima-k8s.k8s
```

The SSH connection goes through `kubectl`, so it needs no open ports. `dev start` authorizes `~/.ssh/id_ed25519.pub` by default. Use `--ssh-public-key <path>` to select another key.

Replace the dev container with a new one. This keeps the home directory and the settings, and runs the install plugins again:

```bash
dev restart
```

`dev restart` does not apply changed settings. Use `dev start` for that.

Remove the dev container. This keeps the home directory, the secrets, the registry and the settings:

```bash
dev stop
```

Remove the dev container, the home directory, and the env and plugin secrets. This keeps the registry, the settings and the SSH host entry, so `dev start` starts a dev container with an empty home directory:

```bash
dev reset
```

`dev reset` keeps mounted secrets that `dev` did not create, for example a Secret that another tool manages.

Remove everything that `dev reset` removes, and also the registry, the settings, the SSH key and the SSH host entry:

```bash
dev destroy
```

`dev reset` and `dev destroy` wait 10 seconds before they delete data. Press Ctrl+C to abort. Use `--yes` to skip the wait.

## Backup and restore

A backup holds the data that you cannot build again:

- the home directory, without `~/.cache`
- the `dev-env` Secret
- the Secrets that `dev env mount` added, and the list of mounted Secrets
- the `dev-plugins` Secret

A backup does not hold the caches, the registry images, the settings or the SSH key.

```bash
dev stop
dev backup create                          # write ./dev-backup-<namespace>-<context>-<time>.tar.gz
dev backup restore dev-backup-tkendrick-colima-k8s-20250101T120000Z.tar.gz
```

`dev backup create` does not replace an existing file. Use `--overwrite` to replace it. The command replaces the file only after the backup is complete.

The backup file contains the secret values in plain text. `dev` writes it with mode 600, so only your user can read it.

`dev backup restore` replaces the home directory and the Secrets with the contents of the file. It deletes files and Secret keys that are not in the backup. It checks the file before it deletes anything, and waits 10 seconds for Ctrl+C (skip the wait with `--yes`).

Both commands refuse to run while the dev container runs. Use `--force` to change this:

- `dev backup create --force` reads the home directory while the dev container runs. Files that change during the backup can be incomplete in the backup.
- `dev backup restore --force` stops the dev container, and starts it again after the restore.

You can restore a backup into another namespace or cluster. Use `--node` if the namespace has no settings and the cluster has more than one node.

The backup file is a gzip tarball:

- `manifest.json`: the format version, the namespace, the context, the creation time and the names of the mounted Secrets
- `home.tar`: a tarball of the home directory, with the numeric file owners, the permissions and the extended attributes
- `secrets/<name>.json`: the base64-encoded keys of each Secret

## Ports

Forward local ports to ports of the dev container. The forwarding runs until you press Ctrl-C:

```bash
dev port-forward 3000               # local port 3000 to port 3000
dev port-forward 8080:3000 5432     # local port 8080 to port 3000, and local port 5432 to port 5432
```

The forwarded ports listen on `127.0.0.1`. Use `--address 0.0.0.0` to accept connections from other machines on your network. The forwarding stops when the dev container restarts.

SSH connections can also forward ports, for example `ssh -L 3000:localhost:3000 tkendrick.colima-k8s.k8s`. VS Code Remote-SSH forwards the ports of new servers in the dev container automatically.

## Environment variables and secrets

`dev env` manages Kubernetes Secrets. Each key of a mounted Secret becomes an environment variable in new shells in the dev container. The dev container always mounts the `dev-env` Secret.

```bash
dev env import zsh-env/.*.env              # copy local .env files into dev-env
dev env set GITLAB_TOKEN                   # prompt for the value (or read it from stdin)
dev env list                               # list the keys (not the values)
dev env mount aws-credentials              # mount another Secret of the namespace
```

Changes to Secret values reach new shells in about a minute, without a restart. `dev env mount` and `dev env unmount` restart the dev container.

## Install plugins

Git ignores the install plugins that start with a dot, so the image does not contain them. `dev plugins` copies such plugin files into the `dev-plugins` Secret. The dev container runs the plugin files in this Secret together with the plugins in the image. See [install.md](./install.md#install-plugins) for the plugin file names.

```bash
dev plugins sync scripts/install.d/.*.sh   # replace the files in dev-plugins with the given files
dev plugins list                           # list the files
dev plugins reset                          # remove all files
```

`dev plugins sync` removes the files that are not in its arguments.

The dev container runs the plugins when it starts. Changes take effect on the next start. Run `dev restart` to apply them now. The dev container runs only `config` files and `env` files. It does not run `packages` files.

## Images

Each namespace has an image registry. The registry runs on the network of the node. The node pulls from it on `localhost`, without registry configuration.

- Push images to `$DEV_REGISTRY_PUSH` (e.g. `registry.tkendrick.svc:5000/app:1.0`).
- Refer to the same images in pod specs as `$DEV_REGISTRY_PULL` (e.g. `localhost:5000/app:1.0`).

For example, inside the dev container:

```bash
docker buildx build --tag "$DEV_REGISTRY_PUSH/app:1.0" --push .
```

Pods that use these images must run on the same node as the registry.

The registry keeps its images in temporary storage. A registry restart loses the images. Run `dev build` again to restore them.

### Prune old dev images

Each `dev build` pushes a new tag of the dev image. The registry keeps the older tags until it restarts, and they use space on the node disk. A prune removes them:

```bash
dev prune --dry-run   # print the tags that a prune removes
dev prune
dev build --prune     # build, then prune
```

A prune keeps two tags of the dev image:

- the tag of the last build
- the tag that the dev container Deployment runs, so that a restarted dev container can pull its image

A prune does these steps:

1. Remove the other tags of the dev image from the registry.
2. Run the registry garbage collection. It deletes the manifests that have no tag, and then the layers that no manifest uses.

The garbage collection applies to all repositories in the registry. It deletes untagged manifests of your own images too.

Do not prune while an image push to the registry runs, for example a `docker buildx build --push` in the dev container. The garbage collection can delete the layers of an image that is not complete, and the image is then damaged.

A prune does not remove images from the node. The kubelet deletes unused images from the node when the node disk is almost full.

The registry configuration has no layer metadata cache. The cache keeps deleted layers in memory, and a later push then skips the upload of those layers.

## Dev Containers

The image declares Dev Container metadata, so a project can use it as a base image:

```jsonc
// .devcontainer/devcontainer.json
{
  "image": "localhost:5000/dev:<tag>"
}
```

When a Dev Container starts, it registers the dotfiles configuration in the home directory. It does not start the SSH server.

## Limitations

- The dev container loses tools that `mise use` adds when it restarts. Add the tools to `config/mise/mise.toml` and run `dev build` instead.
- The dev container loses the caches in `~/.cache` when it restarts.
- The `sandbox` command has no effect on Linux. It runs the command without restrictions.
