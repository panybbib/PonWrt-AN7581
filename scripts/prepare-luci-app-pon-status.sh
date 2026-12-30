#!/usr/bin/env bash
# Stage the ONU optical telemetry card from naoki66/OpenWrt_ONU_CONFIG.
# Only luci-app-pon-status is imported; unrelated ONU provisioning pages are not.
set -Eeuo pipefail

source "$GITHUB_WORKSPACE/upstream.lock"

readonly SOURCE_REPO="$PON_STATUS_UI_REPO"
readonly SOURCE_COMMIT="$PON_STATUS_UI_COMMIT"
readonly SOURCE_DIR="$PWD/tmp/naoki66-openwrt-onu-config"
readonly SOURCE_PACKAGE="$SOURCE_DIR/luci-app-pon-status"
readonly DEST_PACKAGE="$PWD/package/custom/luci-app-pon-status"
readonly SOURCE_VIEW="$SOURCE_PACKAGE/htdocs/luci-static/resources/view/status/include/29a_pon.js"
readonly SOURCE_ACL="$SOURCE_PACKAGE/root/usr/share/rpcd/acl.d/luci-app-pon-status.json"
readonly STATUS_VIEW="$DEST_PACKAGE/htdocs/luci-static/resources/view/status/include/29a_pon.js"
readonly STATUS_ACL="$DEST_PACKAGE/root/usr/share/rpcd/acl.d/luci-app-pon-status.json"

die() {
  echo "::error::[ONU optics] $*" >&2
  exit 1
}

[ -f "$PWD/include/toplevel.mk" ] || die "must run from the OpenWrt source root"
[[ "$SOURCE_COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "PON_STATUS_UI_COMMIT must be a full 40-character SHA"
command -v git >/dev/null 2>&1 || die "git is required"
mkdir -p "$PWD/tmp" "$PWD/package/custom"
rm -rf "$SOURCE_DIR"

echo "[ONU optics] Fetching luci-app-pon-status at $SOURCE_COMMIT ..."
git init -q "$SOURCE_DIR"
git -C "$SOURCE_DIR" remote add origin "$SOURCE_REPO"
git -C "$SOURCE_DIR" fetch --quiet --depth=1 --filter=blob:none origin "$SOURCE_COMMIT"
git -C "$SOURCE_DIR" sparse-checkout init --cone
git -C "$SOURCE_DIR" sparse-checkout set luci-app-pon-status
git -C "$SOURCE_DIR" checkout --quiet --detach FETCH_HEAD

actual_commit="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
[ "$actual_commit" = "$SOURCE_COMMIT" ] || die "source revision mismatch: expected $SOURCE_COMMIT, got $actual_commit"

[ -f "$SOURCE_PACKAGE/Makefile" ] || die "luci-app-pon-status/Makefile is missing"
grep -Fq 'LUCI_TITLE:=LuCI PON optics and port rate overview card' "$SOURCE_PACKAGE/Makefile" \
  || die "unexpected luci-app-pon-status package metadata"
grep -Fq 'LUCI_DEPENDS:=+luci-base +luci-mod-status +airoha-ponctl' "$SOURCE_PACKAGE/Makefile" \
  || die "unexpected luci-app-pon-status runtime dependencies"
[ -s "$SOURCE_VIEW" ] || die "PON optics overview view is missing"
[ -s "$SOURCE_ACL" ] || die "rpcd ACL for PON optics status is missing"

python3 - "$SOURCE_ACL" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as stream:
    acl = json.load(stream)
assert "luci-app-pon-status" in acl, "missing luci-app-pon-status ACL group"
PY

for field in rx_power_dbm tx_power_dbm temperature_celsius voltage_volts tx_bias_ma; do
  grep -Fq "$field" "$SOURCE_VIEW" || die "optical telemetry field missing from view: $field"
done
grep -Fq "status', '--json'" "$SOURCE_VIEW" || die "view does not consume ponctl JSON status"
grep -Fq "uci.load('pon')" "$SOURCE_VIEW" || die "view does not discover configured PON interfaces"

rm -rf "$DEST_PACKAGE"
cp -a "$SOURCE_PACKAGE" "$DEST_PACKAGE"

# Make the overview card explicit about the ONU optics it represents.
python3 - "$STATUS_VIEW" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old_title = "title: 'PON 光模块',"
new_title = "title: 'ONU 光模块',"
if text.count(old_title) != 1:
    raise SystemExit("expected exactly one upstream PON optics title")
text = text.replace(old_title, new_title, 1)

helper = """function numericField(frontend, field) {
\tif (frontend == null || frontend.error ||
\t    !Object.prototype.hasOwnProperty.call(frontend, field))
\t\treturn null;

\tvar value = Number(frontend[field]);
\treturn isFinite(value) ? value : null;
}

"""
marker = "function powerStatus(kind, value, hasSignal) {"
if text.count(marker) != 1:
    raise SystemExit("powerStatus insertion point changed")
if "function numericField(frontend, field)" not in text:
    text = text.replace(marker, helper + marker, 1)

old_power = """\tvar value = null;

\tif (frontend != null && !frontend.error && Object.prototype.hasOwnProperty.call(frontend, field))
\t\tvalue = Number(frontend[field]);
"""
if old_power not in text:
    raise SystemExit("powerPanel numeric read block changed")
text = text.replace(old_power, "\tvar value = numericField(frontend, field);\n", 1)

old_row = """\t\tif (frontend == null || frontend.error)
\t\t\tvalue = '读取失败';
\t\telse if (!Object.prototype.hasOwnProperty.call(frontend, field))
\t\t\tvalue = '不支持';
\t\telse
\t\t\tvalue = Number(frontend[field]).toFixed(digits) + ' ' + unit;
"""
new_row = """\t\tvar numeric = numericField(frontend, field);

\t\tif (numeric == null) {
\t\t\tif (frontend == null || frontend.error)
\t\t\t\tvalue = '读取失败';
\t\t\telse if (!Object.prototype.hasOwnProperty.call(frontend, field))
\t\t\t\tvalue = '不支持';
\t\t\telse
\t\t\t\tvalue = '数据异常';
\t\t}
\t\telse {
\t\t\tvalue = numeric.toFixed(digits) + ' ' + unit;
\t\t}
"""
if old_row not in text:
    raise SystemExit("voltAmpPanel numeric read block changed")
text = text.replace(old_row, new_row, 1)

old_temp = """\tif (frontend == null || frontend.error)
\t\tvalue = '读取失败';
\telse if (!Object.prototype.hasOwnProperty.call(frontend, 'temperature_celsius'))
\t\tvalue = '不支持';
\telse
\t\tvalue = Number(frontend.temperature_celsius).toFixed(2) + ' °C';
"""
new_temp = """\tvar numeric = numericField(frontend, 'temperature_celsius');

\tif (numeric == null) {
\t\tif (frontend == null || frontend.error)
\t\t\tvalue = '读取失败';
\t\telse if (!Object.prototype.hasOwnProperty.call(frontend, 'temperature_celsius'))
\t\t\tvalue = '不支持';
\t\telse
\t\t\tvalue = '数据异常';
\t}
\telse {
\t\tvalue = numeric.toFixed(2) + ' °C';
\t}
"""
if old_temp not in text:
    raise SystemExit("tempStatePanel numeric read block changed")
text = text.replace(old_temp, new_temp, 1)

old_render = """\t\tvar cards = data.map(function(item) {
\t\t\tvar box = renderBox(item);

\t\t\tif (box && box.style) {
\t\t\t\tbox.style.minWidth = '0';
\t\t\t\tbox.style.width = '100%';
\t\t\t}

\t\t\treturn box;
\t\t});
\t\tvar note = E('div', {
\t\t\t'class': 'cbi-section-descr',
\t\t\t'style': 'grid-column: 1 / -1; width: 100%; font-size: 12px; opacity: 0.75; margin-top: 4px'
\t\t}, '光功率分级为参考阈值，实际告警范围以光模块规格书、线路预算及运营商要求为准。');

\t\treturn E('div', {
\t\t\t'class': 'network-status-table',
\t\t\t'style': 'display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; align-items: stretch; width: 100%'
\t\t}, cards.concat([note]));
"""
new_render = """
\t\tvar cards = data.map(function(item) {
\t\t\tvar box = renderBox(item);
\t\t\tif (box && box.style) {
\t\t\t\tbox.style.setProperty('flex', '1 1 320px', 'important');
\t\t\t\tbox.style.setProperty('min-width', '280px', 'important');
\t\t\t\tbox.style.setProperty('max-width', '100%', 'important');
\t\t\t\tbox.style.setProperty('width', 'auto', 'important');
\t\t\t\tbox.style.setProperty('box-sizing', 'border-box', 'important');
\t\t\t}
\t\t\treturn box;
\t\t});
\t\tvar note = E('div', {
\t\t\t'class': 'cbi-section-descr',
\t\t\t'style': 'flex: 1 1 100%; width: 100%; box-sizing: border-box; font-size: 12px; opacity: 0.75; margin-top: 4px'
\t\t}, '光功率分级为参考阈值，实际告警范围以光模块规格书、线路预算及运营商要求为准。');
\t\treturn E('div', {
\t\t\t'class': 'network-status-table pon-optics-layout',
\t\t\t'style': 'display: flex !important; flex-direction: row !important; flex-wrap: wrap !important; align-items: stretch; gap: 12px; width: 100%; box-sizing: border-box'
\t\t}, cards.concat([note]));
"""
if old_render in text:
    text = text.replace(old_render, new_render, 1)
else:
    # The pinned upstream revision now renders each PON line through renderBox()
    # directly; retain that layout and add the responsive wrapper/note here.
    current_render = """\t\treturn E('div', { 'class': 'network-status-table' }, data.map(renderBox));"""
    responsive_render = """
\t\tvar cards = data.map(function(item) {
\t\t\tvar box = renderBox(item);
\t\t\tif (box && box.style) {
\t\t\t\tbox.style.setProperty('flex', '1 1 320px', 'important');
\t\t\t\tbox.style.setProperty('min-width', '280px', 'important');
\t\t\t\tbox.style.setProperty('max-width', '100%', 'important');
\t\t\t\tbox.style.setProperty('width', 'auto', 'important');
\t\t\t\tbox.style.setProperty('box-sizing', 'border-box', 'important');
\t\t\t}
\t\t\treturn box;
\t\t});
\t\tvar note = E('div', {
\t\t\t'class': 'cbi-section-descr',
\t\t\t'style': 'flex: 1 1 100%; width: 100%; box-sizing: border-box; font-size: 12px; opacity: 0.75; margin-top: 4px'
\t\t}, '光功率分级为参考阈值，实际告警范围以光模块规格书、线路预算及运营商要求为准。');
\t\treturn E('div', {
\t\t\t'class': 'network-status-table pon-optics-layout',
\t\t\t'style': 'display: flex !important; flex-direction: row !important; flex-wrap: wrap !important; align-items: stretch; gap: 12px; width: 100%; box-sizing: border-box'
\t\t}, cards.concat([note]));
"""
    if text.count(current_render) != 1:
        raise SystemExit(
            "unexpected upstream render() layout: "
            f"legacy={text.count(old_render)}, current={text.count(current_render)}"
        )
    text = text.replace(current_render, responsive_render, 1)
path.write_text(text, encoding="utf-8")
PY

grep -Fq "title: 'ONU 光模块'" "$STATUS_VIEW" || die "ONU optics title update failed"
grep -Fq "function numericField(frontend, field)" "$STATUS_VIEW" || die "finite numeric validation helper missing"
grep -Fq "光功率分级为参考阈值" "$STATUS_VIEW" || die "optical threshold note missing"
grep -Fq "setProperty('flex', '1 1 320px', 'important')" "$STATUS_VIEW" || die "ONU optics card horizontal sizing missing"
grep -Fq "display: flex !important" "$STATUS_VIEW" || die "ONU optics horizontal flex layout missing"

if command -v node >/dev/null 2>&1; then
  node --check "$STATUS_VIEW"
else
  echo "::warning::node is unavailable; skipped LuCI JavaScript syntax check"
fi

# The optics card is loaded inside the existing Status -> Overview route.
# Bind its least-privilege rpcd ACL group to that route so non-root LuCI sessions
# can read ponctl and /etc/config/pon without granting those rights globally.
readonly STATUS_MENU="$PWD/feeds/luci/modules/luci-mod-status/root/usr/share/luci/menu.d/luci-mod-status.json"
[ -s "$STATUS_MENU" ] || die "luci-mod-status menu JSON is missing: $STATUS_MENU"
python3 - "$STATUS_MENU" <<'PY'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
menu = json.loads(path.read_text(encoding="utf-8"))
overview = menu.get("admin/status/overview")
if not isinstance(overview, dict):
    raise SystemExit("admin/status/overview menu entry is missing")
depends = overview.setdefault("depends", {})
acl = depends.setdefault("acl", [])
if not isinstance(acl, list):
    raise SystemExit("admin/status/overview depends.acl is not a list")
if "luci-app-pon-status" not in acl:
    acl.append("luci-app-pon-status")
path.write_text(json.dumps(menu, ensure_ascii=False, indent="\t") + "\n", encoding="utf-8")
PY
python3 -m json.tool "$STATUS_MENU" >/dev/null
grep -Fq '"luci-app-pon-status"' "$STATUS_MENU" || die "ONU optics ACL is not bound to Status -> Overview"

[ -f "$DEST_PACKAGE/Makefile" ] || die "luci-app-pon-status package was not staged"
python3 - "$DEST_PACKAGE/root/usr/share/rpcd/acl.d/luci-app-pon-status.json" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as stream:
    json.load(stream)
PY

# Register package/custom as a feed and install the imported LuCI app so
# its Kconfig symbol and package metadata are visible to make defconfig.
readonly CUSTOM_FEED_LINE="src-link custom $PWD/package/custom"
if grep -qE '^src-link[[:space:]]+custom[[:space:]]+' "$PWD/feeds.conf.default"; then
  grep -qxF "$CUSTOM_FEED_LINE" "$PWD/feeds.conf.default" || die "a different custom feed path is already configured"
else
  printf '%s\n' "$CUSTOM_FEED_LINE" >> "$PWD/feeds.conf.default"
fi
./scripts/feeds update custom
./scripts/feeds install -f -p custom luci-app-pon-status
[ -L "$PWD/package/feeds/custom/luci-app-pon-status" ] || die "custom PON status feed link is missing"
[ "$(readlink -f "$PWD/package/feeds/custom/luci-app-pon-status")" = "$(readlink -f "$DEST_PACKAGE")" ] || die "PON status package does not resolve to the pinned source"

rm -rf "$SOURCE_DIR"
echo "[ONU optics] Staged luci-app-pon-status"
echo "[ONU optics] Source commit: $SOURCE_COMMIT"
echo "[ONU optics] Metrics: Rx/Tx optical power, temperature, voltage, TX bias, ONU state and PON rate"
