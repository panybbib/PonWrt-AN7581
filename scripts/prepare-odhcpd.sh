#!/usr/bin/env bash
set -euo pipefail

TOP_DIR="${GITHUB_WORKSPACE:-$PWD}"
readonly PATCH_SRC="$TOP_DIR/patches/odhcpd/100-dhcpv6-use-netifd-delegated-prefix-pool.patch"
readonly PKG_DIR="$TOP_DIR/package/network/services/odhcpd"
readonly PKG_MAKEFILE="$PKG_DIR/Makefile"
readonly PATCH_DIR="$PKG_DIR/patches"
readonly PATCH_DST="$PATCH_DIR/100-dhcpv6-use-netifd-delegated-prefix-pool.patch"
readonly EXPECTED_ODHCPD_REV="d9dd1aa8a754e434cda67ce6bf6f09d0869ecb08"

die() { echo "::error::$*" >&2; exit 1; }

[ -f "$PATCH_SRC" ] || die "Missing DHCPv6-PD pool patch: $PATCH_SRC"
[ -f "$PKG_MAKEFILE" ] || die "Missing local odhcpd package Makefile: $PKG_MAKEFILE"
grep -Fq "PKG_SOURCE_VERSION:=$EXPECTED_ODHCPD_REV" "$PKG_MAKEFILE" ||
  die "odhcpd source revision changed; revalidate the PD patch before staging"
grep -Fq "statefiles_dirty(iface);" "$PATCH_SRC" ||
  die "odhcpd patch is not adapted to the current statefiles_dirty() API"
if grep -Fq "iface->update_statefile = true;" "$PATCH_SRC"; then
  die "Stale odhcpd update_statefile API found in the patch"
fi

mkdir -p "$PATCH_DIR"
if [ -f "$PATCH_DST" ] && ! cmp -s "$PATCH_SRC" "$PATCH_DST"; then
  die "Conflicting odhcpd patch already exists at $PATCH_DST"
fi
install -m 0644 "$PATCH_SRC" "$PATCH_DST"

echo "[OK] Staged DHCPv6-PD pool patch for odhcpd $EXPECTED_ODHCPD_REV"
