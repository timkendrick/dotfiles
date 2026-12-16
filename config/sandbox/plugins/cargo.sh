#!/usr/bin/env bash
# Allow read-only access to the Cargo home, with read+write access to its download caches and package cache locks
set -euo pipefail

cargo_home="${CARGO_HOME:-$HOME/.cargo}"

echo ";; Allow read-only access to the Cargo home"
echo "(allow file-read* (subpath \"$cargo_home\"))"
echo ";; Allow read+write access to the registry and git download caches"
echo "(allow file-read* file-write* (subpath \"$cargo_home/registry\"))"
echo "(allow file-read* file-write* (subpath \"$cargo_home/git\"))"
echo ";; Allow cargo to lock the package cache, without granting writes to the cache usage database"
echo "(allow file-read* file-write* (literal \"$cargo_home/.package-cache\"))"
echo "(allow file-read* file-write* (literal \"$cargo_home/.package-cache-mutate\"))"
