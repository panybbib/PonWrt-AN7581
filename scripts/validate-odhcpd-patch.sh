#!/usr/bin/env bash
set -euo pipefail

readonly TOP_DIR="${GITHUB_WORKSPACE:-$PWD}"
readonly PATCH_SRC="$TOP_DIR/patches/odhcpd/100-dhcpv6-use-netifd-delegated-prefix-pool.patch"
readonly EXPECTED_ODHCPD_REV="d9dd1aa8a754e434cda67ce6bf6f09d0869ecb08"
readonly TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

die() { echo "::error::$*" >&2; exit 1; }

[ -s "$PATCH_SRC" ] || die "Missing or empty odhcpd PD pool patch"
if LC_ALL=C grep -q $'\r' "$PATCH_SRC"; then
  die "odhcpd patch must use LF line endings"
fi

git -C "$TMP_DIR" init -q
git -C "$TMP_DIR" remote add origin https://git.openwrt.org/project/odhcpd.git
git -C "$TMP_DIR" fetch --depth 1 origin "$EXPECTED_ODHCPD_REV"
git -C "$TMP_DIR" checkout --detach -q FETCH_HEAD
ACTUAL_REV="$(git -C "$TMP_DIR" rev-parse HEAD)"
[ "$ACTUAL_REV" = "$EXPECTED_ODHCPD_REV" ] ||
  die "Expected odhcpd $EXPECTED_ODHCPD_REV, got $ACTUAL_REV"

echo "[odhcpd] Verify exact patch applicability (fuzz=0)..."
patch --dry-run --fuzz=0 -d "$TMP_DIR" -p1 < "$PATCH_SRC"
echo "[odhcpd] Dry-run passed; applying patch to isolated source tree..."
patch --fuzz=0 -d "$TMP_DIR" -p1 < "$PATCH_SRC"

grep -Fq "independent IA_NA address-change processing" "$TMP_DIR/src/dhcpv6-ia.c" ||
  die "IA_NA address-change preservation marker missing after patch"
grep -Fq "statefiles_dirty(iface);" "$TMP_DIR/src/dhcpv6-ia.c" ||
  die "statefiles_dirty() API missing after patch"
grep -Fq "dhcpv6_ia_get_addrs" "$TMP_DIR/src/dhcpv6-ia.c" ||
  die "PD pool selector missing after patch"

echo "[OK] odhcpd patch applies cleanly to $EXPECTED_ODHCPD_REV with fuzz=0"
