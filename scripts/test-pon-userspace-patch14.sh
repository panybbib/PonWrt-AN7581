#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CARGO="${CARGO:-$ROOT/staging_dir/host/bin/cargo}"
RUSTC="${RUSTC:-$ROOT/staging_dir/host/bin/rustc}"

for tool in "$CARGO" "$RUSTC"; do
    if [ ! -x "$tool" ]; then
        echo "::error::Required Rust host tool is missing: $tool" >&2
        exit 1
    fi
done

export RUSTC
export PATH="$(dirname "$CARGO"):$PATH"

echo "==> Patch 14: airoha-pon-daemons unit tests"
"$CARGO" test --locked --manifest-path "$ROOT/feeds/pon_userspace/airoha-pon-daemons/src/Cargo.toml"

echo "==> Patch 14: airoha-ponctl DDMI/status unit tests"
"$CARGO" test --locked --manifest-path "$ROOT/feeds/pon_userspace/airoha-ponctl/src/Cargo.toml"

echo "[OK] Patch 14 userspace tests passed"
