#!/usr/bin/env bash
# Register the repository-owned PPPoE Relay LuCI package and apply the
# matching rp-pppoe-relay diagnostic fix from the AN758X reference branch.
set -Eeuo pipefail
: "${GITHUB_WORKSPACE:=$PWD}"
readonly PPP_RELAY_LOCAL="$GITHUB_WORKSPACE/package/local/luci-app-pppoe-relay"
readonly PPP_RELAY_FEED_LINE="src-link local $GITHUB_WORKSPACE/package/local"
die() { echo "::error::[PPPoE Relay] $*" >&2; exit 1; }

[ -f "$PWD/include/toplevel.mk" ] || die "must run from the OpenWrt source root"
[ -f "$PPP_RELAY_LOCAL/Makefile" ] || die "local luci-app-pppoe-relay Makefile is missing"
[ -s "$PPP_RELAY_LOCAL/po/zh_Hans/pppoe-relay.po" ] || die "Simplified Chinese translation is missing"
[ -f "$PWD/feeds/packages/net/rp-pppoe/Makefile" ] || die "rp-pppoe feed source is missing"
grep -Fq 'files/pppoe-relay.init $(1)/etc/init.d/pppoe-relay' "$PWD/feeds/packages/net/rp-pppoe/Makefile" || die "rp-pppoe-relay init-script ownership changed"

python3 - "$PWD/feeds/packages/net/rp-pppoe/Makefile" <<'PY'
from pathlib import Path
import re, sys
s = Path(sys.argv[1]).read_text(encoding="utf-8")
def block(name):
    start = s.find(f"define Package/{name}\n")
    if start < 0: raise SystemExit(f"missing package definition: {name}")
    end = s.find("\ndefine Package/", start + 1)
    return s[start:] if end < 0 else s[start:end]
if not re.search(r"^\s*DEPENDS:=ppp\s*$", block("rp-pppoe-common"), re.M):
    raise SystemExit("rp-pppoe-common must depend on ppp")
if not re.search(r"^\s*DEPENDS:=\+rp-pppoe-common\s*$", block("rp-pppoe-relay"), re.M):
    raise SystemExit("rp-pppoe-relay must depend on rp-pppoe-common")
print("[OK] PPPoE Relay runtime dependency chain verified")
PY

readonly PPP_RELAY_INIT="$PWD/feeds/packages/net/rp-pppoe/files/pppoe-relay.init"
[ -f "$PPP_RELAY_INIT" ] || die "rp-pppoe-relay init script is missing"
python3 - "$PPP_RELAY_INIT" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
old = '[ -z "${NEED_INTFS}" ] || return 1 # need at least 2 interfaces, one for server(s) and one for client(s)'
new = '''if [ -n "${NEED_INTFS}" ]; then
		logger -t pppoe-relay "Not started: unable to resolve required netifd interfaces (missing=${NEED_INTFS}; server=${server_interfaces}; client=${client_interfaces})"
		return 1
	fi'''
marker = "unable to resolve required netifd interfaces"
if marker not in s:
    if old not in s: raise SystemExit("unexpected rp-pppoe-relay init script; refusing blind patch")
    s = s.replace(old, new, 1)
    p.write_text(s, encoding="utf-8")
if marker not in p.read_text(encoding="utf-8"):
    raise SystemExit("PPPoE Relay diagnostic patch verification failed")
print("[OK] PPPoE Relay interface-resolution diagnostics verified")
PY

if grep -qE '^src-link[[:space:]]+local[[:space:]]+' feeds.conf.default; then
  grep -qxF "$PPP_RELAY_FEED_LINE" feeds.conf.default || die "a different local feed path is already configured"
else
  printf '%s\n' "$PPP_RELAY_FEED_LINE" >> feeds.conf.default
fi
./scripts/feeds update local
rm -rf "$PWD/package/feeds/luci/luci-app-pppoe-relay"
mkdir -p "$PWD/package/feeds/local"
rm -f "$PWD/package/feeds/local/luci-app-pppoe-relay"
ln -s "$PPP_RELAY_LOCAL" "$PWD/package/feeds/local/luci-app-pppoe-relay"
[ -L "$PWD/package/feeds/local/luci-app-pppoe-relay" ] || die "local package symlink missing"
[ -f "$PWD/package/feeds/local/luci-app-pppoe-relay/Makefile" ] || die "local package Makefile not reachable"
[ "$(readlink -f "$PWD/package/feeds/local/luci-app-pppoe-relay")" = "$(readlink -f "$PPP_RELAY_LOCAL")" ] || die "local package symlink resolves incorrectly"
[ ! -e "$PWD/package/feeds/luci/luci-app-pppoe-relay" ] || die "competing upstream LuCI package remains active"
echo "[OK] Repository-owned PPPoE Relay UI and Chinese translation registered."
