#!/usr/bin/env bash
# Apply the local FPGA-timing / regeneration patches on top of the
# upstream-pinned submodule checkouts. Idempotent: skips a patch that is
# already applied. Run once after `git submodule update --init --recursive`.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

apply() { # apply <repo-dir> <patch-file>
    local repo=$1 patch=$2
    if git -C "$ROOT/$repo" apply --check --reverse "$ROOT/$patch" >/dev/null 2>&1; then
        echo "[setup] $patch already applied in $repo"
    elif git -C "$ROOT/$repo" apply --check "$ROOT/$patch" >/dev/null 2>&1; then
        git -C "$ROOT/$repo" apply "$ROOT/$patch"
        echo "[setup] applied $patch in $repo"
    else
        echo "[setup] ERROR: $patch does not apply to $repo" >&2
        exit 1
    fi
}

apply deps/cva6/core/cache_subsystem/hpdcache patches/hpdcache-bufferable-attribute.patch
apply deps/cva6 patches/cva6-fpu-latency-artix7.patch
apply deps/serial_link patches/serial_link-regen-4ch8lanes.patch

echo "[setup] done"
