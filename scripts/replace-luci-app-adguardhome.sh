#!/usr/bin/env bash
# Replace the LuCI AdGuard Home package in the luci feed with kenzok8's
# maintained package. The exact upstream commit is pinned for reproducible builds.
set -Eeuo pipefail

readonly SOURCE_REPO="https://github.com/kenzok8/openwrt-packages.git"
readonly SOURCE_COMMIT="14ce7c68f8576329f9fa41ea9288a0f03bfdbf45"
readonly PACKAGE_NAME="luci-app-adguardhome"
readonly ROOT_DIR="$PWD"
readonly SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SOURCE_DIR="$ROOT_DIR/tmp/kenzok8-openwrt-packages-adguardhome"
readonly SOURCE_PACKAGE="$SOURCE_DIR/$PACKAGE_NAME"
readonly FEED_PACKAGE="$ROOT_DIR/feeds/luci/applications/$PACKAGE_NAME"
readonly FEED_LINK="$ROOT_DIR/package/feeds/luci/$PACKAGE_NAME"

die() {
  echo "::error::[AdGuardHome] $*" >&2
  exit 1
}

[ -f "$ROOT_DIR/include/toplevel.mk" ] || die "must run from the OpenWrt source root"
[ -f "$ROOT_DIR/feeds/luci/luci.mk" ] || die "LuCI feed is missing; run feeds update/install first"
[ -d "$ROOT_DIR/feeds/luci/applications" ] || die "LuCI applications directory is missing"
command -v git >/dev/null 2>&1 || die "git is required"

echo "[AdGuardHome] Fetching kenzok8 package at $SOURCE_COMMIT ..."
rm -rf "$SOURCE_DIR"
mkdir -p "$ROOT_DIR/tmp" "$ROOT_DIR/package/feeds/luci"

git init -q "$SOURCE_DIR"
git -C "$SOURCE_DIR" remote add origin "$SOURCE_REPO"
git -C "$SOURCE_DIR" fetch --quiet --depth=1 --filter=blob:none origin "$SOURCE_COMMIT"
git -C "$SOURCE_DIR" sparse-checkout init --cone
git -C "$SOURCE_DIR" sparse-checkout set "$PACKAGE_NAME"
git -C "$SOURCE_DIR" checkout --quiet --detach FETCH_HEAD
actual_commit="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
[ "$actual_commit" = "$SOURCE_COMMIT" ] || die "source revision mismatch: expected $SOURCE_COMMIT, got $actual_commit"

[ -f "$SOURCE_PACKAGE/Makefile" ] || die "upstream $PACKAGE_NAME/Makefile is missing"
grep -q '^PKG_NAME:=luci-app-adguardhome$' "$SOURCE_PACKAGE/Makefile" \
  || die "upstream Makefile does not declare PKG_NAME:=luci-app-adguardhome"
grep -q 'include $(TOPDIR)/feeds/luci/luci.mk' "$SOURCE_PACKAGE/Makefile" \
  || die "upstream package is not using the current LuCI feed build system"

# Replace only the package directory inside feeds/luci. The feed symlink in
# package/feeds/luci is recreated below so no older package copy remains active.
rm -rf "$FEED_PACKAGE"
cp -a "$SOURCE_PACKAGE" "$FEED_PACKAGE"

# Fix stale dnsmasq upstream entries before the package is indexed for compilation.
python3 "$SCRIPT_DIR/patch-luci-app-adguardhome.py" "$FEED_PACKAGE/root/etc/init.d/AdGuardHome"

# Keep the AdGuardHome binary package available, but let luci-app-adguardhome
# own the only runtime config and init script (capitalized AdGuardHome).
readonly BINARY_PACKAGE_MAKEFILE="$ROOT_DIR/feeds/packages/net/adguardhome/Makefile"
[ -f "$BINARY_PACKAGE_MAKEFILE" ] || die "packages feed adguardhome binary package is missing"
python3 "$SCRIPT_DIR/patch-adguardhome-binary-package.py" "$BINARY_PACKAGE_MAKEFILE"
rm -rf "$FEED_LINK"
ln -s "../../../feeds/luci/applications/$PACKAGE_NAME" "$FEED_LINK"

[ -f "$FEED_LINK/Makefile" ] || die "replacement package is not reachable through package/feeds/luci"
[ "$(readlink -f "$FEED_LINK")" = "$(readlink -f "$FEED_PACKAGE")" ] \
  || die "package/feeds/luci symlink does not point to the replacement source"

rm -rf "$SOURCE_DIR"
echo "[AdGuardHome] Replaced feeds/luci/applications/$PACKAGE_NAME"
echo "[AdGuardHome] Source commit: $SOURCE_COMMIT"
