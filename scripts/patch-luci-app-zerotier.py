#!/usr/bin/env python3
"""Expose per-network enable/disable in the pinned ZeroTier LuCI package."""

from pathlib import Path
import sys

def replace_once(path: Path, old: str, new: str, label: str) -> None:
    text = path.read_text(encoding="utf-8")
    if new in text:
        print(f"[ZeroTier] {label}: already patched")
        return
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"[ZeroTier] {label}: expected one patch anchor, found {count}")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")
    print(f"[ZeroTier] {label}: patched")

if len(sys.argv) != 2:
    raise SystemExit("usage: patch-luci-app-zerotier.py <luci-app-zerotier-directory>")

package = Path(sys.argv[1])
rpc = package / "root/usr/libexec/rpcd/luci.zerotier"
overview = package / "htdocs/luci-static/resources/view/zerotier/overview.js"

for path in (rpc, overview):
    if not path.is_file():
        raise SystemExit(f"[ZeroTier] required source file is missing: {path}")

replace_once(
    rpc,
    'readonly EXTENDED_FEATURES_OPENWRT="\n"\n',
    'readonly EXTENDED_FEATURES_OPENWRT="\nnetwork_enabled:23.05\n"\n',
    "OpenWrt feature detection",
)

replace_once(
    overview,
    """\t\tif (hasFeature(features, 'network_enabled')) {
\t\t\to = s.option(form.Flag, 'enabled', _('Enable'), _('Join this ZeroTier network when the service is running.'));
\t\t\to.default = o.enabled;
\t\t\to.editable = true;
\t\t}
""",
    """\t\tif (hasFeature(features, 'network_enabled')) {
\t\t\to = s.option(form.Flag, 'enabled', _('Enable'), _('Join this ZeroTier network when the service is running.'));
\t\t\to.enabled = '1';
\t\t\to.disabled = '0';
\t\t\to.default = '1';
\t\t\to.rmempty = false;
\t\t\to.editable = true;
\t\t}
""",
    "network enabled flag",
)

rpc_text = rpc.read_text(encoding="utf-8")
ui_text = overview.read_text(encoding="utf-8")
if "network_enabled:23.05" not in rpc_text:
    raise SystemExit("[ZeroTier] network_enabled is not advertised by rpcd")
if "o.default = '1';" not in ui_text or "o.disabled = '0';" not in ui_text:
    raise SystemExit("[ZeroTier] LuCI network flag defaults are incomplete")


# Complete Simplified Chinese strings used by the status panels and network UI.
TRANSLATIONS_ZH_HANS = {
    "Active Networks": "已加入的网络",
    "Disabled in Global configuration": "已在全局配置中禁用",
    "Disabling ZeroTier service": "正在禁用 ZeroTier 服务",
    "Enabling ZeroTier service": "正在启用 ZeroTier 服务",
    "Failed to perform the requested service action: %s": "执行请求的服务操作失败：%s",
    "For further information, see": "更多信息请参阅",
    "Invalid path": "路径无效",
    "Join ZeroTier": "加入 ZeroTier 网络",
    "Join this ZeroTier network when the service is running.": "服务运行时自动加入此 ZeroTier 网络。",
    "Joined networks reported by the ZeroTier service.": "ZeroTier 服务报告的已加入网络。",
    "Latency, ms": "延迟（毫秒）",
    "LuCI app - %s": "LuCI 应用 - %s",
    "Network - %s": "网络 - %s",
    "Network Device": "网络设备",
    "Network Information": "网络信息",
    "Networks Status": "网络状态",
    "New Network": "新建网络",
    "No networks.": "暂无网络。",
    "No peers.": "暂无节点。",
    "Node Status": "节点状态",
    "Only use this if it was sent from someone you trust.": "仅在二维码由可信任的人提供时使用。",
    "OpenWrt ZeroTier documentation.": "OpenWrt ZeroTier 使用文档。",
    "Path must be absolute (start with /)": "路径必须为绝对路径（以 / 开头）",
    "Peer Information": "节点信息",
    "Peers Status": "节点状态",
    "Peers and paths reported by the ZeroTier service.": "ZeroTier 服务报告的节点及其连接路径。",
    "QR": "二维码",
    "QR code generation requires the luci-lib-uqr package, which is not installed. Install it and try again.": "生成二维码需要安装 luci-lib-uqr 软件包，请先安装后重试。",
    "QR code is not available": "二维码不可用",
    "Restarting ZeroTier service": "正在重启 ZeroTier 服务",
    "See documentation": "查看文档",
    "Show QR code": "显示二维码",
    "Starting ZeroTier service": "正在启动 ZeroTier 服务",
    "Stopping ZeroTier service": "正在停止 ZeroTier 服务",
    "UDP port used by the ZeroTier service. Default is 9993, set to 0 for a random port.": "ZeroTier 服务使用的 UDP 端口。默认值为 9993，设置为 0 时使用随机端口。",
    "Unable to retrieve ZeroTier status": "无法获取 ZeroTier 状态",
    "Use your phone camera to join this ZeroTier network:": "使用手机摄像头扫描以加入此 ZeroTier 网络：",
    "Absolute path to the optional local.conf file.": "可选 local.conf 文件的绝对路径。",
    "A unique 16-digit hexadecimal identifier for a ZeroTier virtual network.": "ZeroTier 虚拟网络唯一的 16 位十六进制标识符。",
    "ZeroTier identity secret for this node. Leave empty to generate one automatically on first start.": "此节点的 ZeroTier 身份密钥。留空则在首次启动时自动生成。",
}

po = package / "po/zh_Hans/zerotier.po"
if not po.is_file():
    raise SystemExit(f"[ZeroTier] Simplified Chinese catalogue is missing: {po}")
po_text = po.read_text(encoding="utf-8")
import re
for msgid, msgstr in TRANSLATIONS_ZH_HANS.items():
    qid = msgid.replace('\\\\', '\\\\\\\\').replace('"', '\\\"')
    qstr = msgstr.replace('\\\\', '\\\\\\\\').replace('"', '\\\"')
    pattern = re.compile(r'(^msgid "' + re.escape(qid) + r'"\nmsgstr )""', re.M)
    if pattern.search(po_text):
        po_text = pattern.sub(lambda m: m.group(1) + '"' + qstr + '"', po_text, count=1)
    elif ('msgid "' + qid + '"') not in po_text:
        po_text += '\nmsgid "' + qid + '"\nmsgstr "' + qstr + '"\n'
po.write_text(po_text, encoding="utf-8")
