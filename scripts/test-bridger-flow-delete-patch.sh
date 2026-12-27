#!/usr/bin/env bash
# Validate the bridger flow-delete retry/lifecycle patch against the exact
# source revision pinned by package/network/services/bridger/Makefile.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE_MK="$ROOT/package/network/services/bridger/Makefile"
PATCH="$ROOT/package/network/services/bridger/patches/100-fix-flow-delete-retry-lifecycle.patch"
IFINDEX_PATCH="$ROOT/package/network/services/bridger/patches/101-fix-flow-offload-ifindex-uninitialized.patch"

for file in "$PACKAGE_MK" "$PATCH" "$IFINDEX_PATCH"; do
  if [[ ! -s "$file" ]]; then
    echo "::error::Required bridger source/patch file is missing: $file"
    exit 1
  fi
done

SOURCE_URL="$(sed -n 's/^PKG_SOURCE_URL[[:space:]]*=[[:space:]]*//p' "$PACKAGE_MK" | head -n1)"
SOURCE_COMMIT="$(sed -n 's/^PKG_SOURCE_VERSION:=//p' "$PACKAGE_MK" | head -n1)"
if [[ -z "$SOURCE_URL" || ! "$SOURCE_COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::error::Unable to resolve the exact bridger source URL/commit from $PACKAGE_MK"
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SRC="$TMP/bridger"

git clone --filter=blob:none --no-checkout "$SOURCE_URL" "$SRC"
git -C "$SRC" fetch --depth=1 origin "$SOURCE_COMMIT"
git -C "$SRC" checkout --detach FETCH_HEAD
ACTUAL_COMMIT="$(git -C "$SRC" rev-parse HEAD)"
if [[ "$ACTUAL_COMMIT" != "$SOURCE_COMMIT" ]]; then
  echo "::error::bridger source pin mismatch: expected $SOURCE_COMMIT, got $ACTUAL_COMMIT"
  exit 1
fi

# Zero-fuzz application is required: this patch is coupled to the pinned source.
git -C "$SRC" apply --check --whitespace=error "$PATCH"
git -C "$SRC" apply --whitespace=error "$PATCH"
git -C "$SRC" apply --check --whitespace=error "$IFINDEX_PATCH"
git -C "$SRC" apply --whitespace=error "$IFINDEX_PATCH"
git -C "$SRC" diff --check

# Static lifecycle assertions: a flow must retain its FDB/list ownership until
# the kernel TC DEL acknowledgement succeeds; device/FDB teardown must retry.
python3 - "$SRC" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
flow = (root / "flow.c").read_text(encoding="utf-8")
device = (root / "device.c").read_text(encoding="utf-8")
fdb = (root / "fdb.c").read_text(encoding="utf-8")
nl = (root / "nl.c").read_text(encoding="utf-8")
flow_h = (root / "flow.h").read_text(encoding="utf-8")
nl_h = (root / "nl.h").read_text(encoding="utf-8")

def require(condition, message):
    if not condition:
        raise SystemExit(f"::error::{message}")

start = flow.find("int bridger_flow_delete(struct bridger_flow *flow)")
end = flow.find("void bridger_check_pending_flow", start)
require(start >= 0 and end > start, "bridger_flow_delete() implementation is missing")
delete_fn = flow[start:end]
ack = delete_fn.find("ret = bridger_nl_flow_offload_del(flow);")
failure = delete_fn.find("if (ret)", ack)
unlink = delete_fn.find("__bridger_flow_unlink(flow);")
release = delete_fn.find("free(flow);")
require(ack >= 0 and failure > ack and unlink > failure and release > unlink,
        "flow teardown must wait for successful TC DEL before unlink/free")
require("int bridger_flow_delete(struct bridger_flow *flow);" in flow_h,
        "flow-delete error propagation prototype is missing")
require("bool delete_pending;" in flow_h,
        "flow delete-pending state is missing")
require("if (flow->delete_pending)" in flow,
        "periodic retry path for pending flow deletion is missing")
require("uloop_timeout_set(&dev->delete_timer, 1000);" in device,
        "device delayed-release retry timer is missing")
require("if (dev->free_pending)" in device,
        "device free-pending guard is missing")
require("if (f->deleting)" in fdb and "uloop_timeout_set(&f->delete_timer, FDB_RETRY_MS);" in fdb,
        "FDB deletion retry lifecycle is missing")
require("last_kernel_error == -ENOENT" in nl,
        "idempotent TC DEL handling for -ENOENT is missing")
require("avl_delete(&offload_flows, &flow->offload_node);" in nl,
        "offload ownership release after successful delete is missing")
require("int ifindex = 0;" in nl,
        "flow offload ifindex must be initialized on every control path")
require("if (ifindex <= 0)" in nl and "return -ENODEV;" in nl,
        "flow offload must reject an invalid interface index before publishing the flow")
require("int bridger_nl_flow_offload_del(struct bridger_flow *flow);" in nl_h,
        "TC DEL error return prototype is missing")

print("[OK] bridger lifecycle and ifindex patches apply cleanly to the pinned source revision")
print("[OK] TC DEL acknowledgement precedes flow unlink/free")
print("[OK] FDB/device deferred teardown and retry guards are present")
PY

echo "[OK] bridger flow-delete retry/lifecycle patch validation passed"
