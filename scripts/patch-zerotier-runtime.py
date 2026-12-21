#!/usr/bin/env python3
"""Make ZeroTier persistent-path handling safe and keep fw4 includes present."""

from pathlib import Path
import sys

def replace_once(path: Path, old: str, new: str, label: str) -> None:
    text = path.read_text(encoding="utf-8")
    if new in text:
        print(f"[ZeroTier] {label}: already patched")
        return
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"[ZeroTier] {label}: expected one patch anchor, found {count}: {path}")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")
    print(f"[ZeroTier] {label}: patched")

if len(sys.argv) != 3:
    raise SystemExit("usage: patch-zerotier-runtime.py <zerotier-init> <zerotier-fw4>")

init = Path(sys.argv[1])
fw4 = Path(sys.argv[2])
for path in (init, fw4):
    if not path.is_file():
        raise SystemExit(f"[ZeroTier] required runtime source is missing: {path}")

old_path_block = """\t# Remove existing link or folder
\trm -rf "@CONFIG_PATH@"

\t# Create link or copy files from config_path to CONFIG_PATH
\tif [ -n "@config_path@" ] && [ "@config_path@" != "@CONFIG_PATH@" ]; then
\t\t[ -d "@config_path@" ] || mkdir -p "@config_path@"

\t\tif [ "@copy_config_path@" -eq 1 ]; then
\t\t\tcp -r "@config_path@" "@CONFIG_PATH@"
\t\telse
\t\t\tln -s "@config_path@" "@CONFIG_PATH@"
\t\tfi
\tfi
"""
new_path_block = """\t# Keep the ZeroTier state directory persistent. Only change the link when
\t# an explicit config_path is configured; never delete the daemon state on
\t# an ordinary restart.
\tif [ -n "@config_path@" ] && [ "@config_path@" != "@CONFIG_PATH@" ]; then
\t\t[ -d "@config_path@" ] || mkdir -p "@config_path@"

\t\tif [ "@copy_config_path@" -eq 1 ]; then
\t\t\trm -rf "@CONFIG_PATH@"
\t\t\tcp -a "@config_path@" "@CONFIG_PATH@"
\t\telif [ -L "@CONFIG_PATH@" ]; then
\t\t\tcurrent_config_path="$(readlink -f "@CONFIG_PATH@")"
\t\t\tdesired_config_path="$(readlink -f "@config_path@")"
\t\t\tif [ "@current_config_path@" != "@desired_config_path@" ]; then
\t\t\t\trm -f "@CONFIG_PATH@"
\t\t\t\tln -s "@config_path@" "@CONFIG_PATH@"
\t\t\tfi
\t\telif [ -e "@CONFIG_PATH@" ]; then
\t\t\techo "ZeroTier CONFIG_PATH exists as a real directory; refusing to replace it with @config_path@" 1>&2
\t\t\treturn 1
\t\telse
\t\t\tln -s "@config_path@" "@CONFIG_PATH@"
\t\tfi
\telse
\t\t[ -d "@CONFIG_PATH@" ] || mkdir -p "@CONFIG_PATH@"
\tfi
"""
for name in ("CONFIG_PATH", "config_path", "copy_config_path", "current_config_path", "desired_config_path"):
    token = "@" + name + "@"
    value = "$" + "{" + name + "}"
    old_path_block = old_path_block.replace(token, value)
    new_path_block = new_path_block.replace(token, value)
replace_once(init, old_path_block, new_path_block, "persistent config path")

old_stop = """stop_service() {
\trm -rf "@CONFIG_PATH@" "@RUN_PATH@"
\tfw4 reload >"/dev/null" 2>&1
}
""".replace("@CONFIG_PATH@", "$" + "{CONFIG_PATH}").replace("@RUN_PATH@", "$" + "{RUN_PATH}")
new_stop = """stop_service() {
\t# CONFIG_PATH contains persistent identity, peer and network state. Do not
\t# remove it while the daemon is shutting down.
\trm -rf "@RUN_PATH@"
\tmkdir -p "@RUN_PATH@/_fw4"
\ttouch "@RUN_PATH@/_fw4/input.nft" "@RUN_PATH@/_fw4/srcnat.nft" "@RUN_PATH@/_fw4/forward.nft"
\tfw4 reload >"/dev/null" 2>&1
}
""".replace("@RUN_PATH@", "$" + "{RUN_PATH}")
replace_once(init, old_stop, new_stop, "stop preserves persistent state")

old_fw = """FW_PATH="/var/run/zerotier-one/_fw4"
[ -d "$FW_PATH" ] || mkdir -p "$FW_PATH"
"""
new_fw = """FW_PATH="/var/run/zerotier-one/_fw4"
[ -d "$FW_PATH" ] || mkdir -p "$FW_PATH"
# fw4 includes all three files unconditionally; keep empty files present when
# a corresponding per-network firewall feature is disabled.
touch "$FW_PATH/input.nft" "$FW_PATH/srcnat.nft" "$FW_PATH/forward.nft"
"""
replace_once(fw4, old_fw, new_fw, "fw4 include placeholders")


# Keep per-feature checks independent. A previously generated input/forward rule
# must not skip the remaining rules for this interface (especially masquerade).
old_input = """\t\t\tgrep -q "$iface" "$FW_PATH/input.nft" 2>"/dev/null" && continue
\t\t\trule="iifname $iface counter accept comment \\"!fw4: Accept ZeroTier input $iface\\""
\t\t\techo "$rule" >> "$FW_PATH/input.nft"
\t\t\tnft insert rule inet fw4 input "$rule"
"""
new_input = """\t\t\tif ! grep -q "$iface" "$FW_PATH/input.nft" 2>"/dev/null"; then
\t\t\t\trule="iifname $iface counter accept comment \\"!fw4: Accept ZeroTier input $iface\\""
\t\t\t\techo "$rule" >> "$FW_PATH/input.nft"
\t\t\t\tnft insert rule inet fw4 input "$rule"
\t\t\tfi
"""
replace_once(fw4, old_input, new_input, "independent input rule generation")

old_forward = """\t\t\tgrep -q "$iface" "$FW_PATH/forward.nft" 2>"/dev/null" && continue
\t\t\tfwd_ifaces="$(uci -q get zerotier."$network_cfg".fw_forward_ifaces)"
\t\t\trule="iifname $iface counter accept comment \\"!fw4: Accept ZeroTier input forward $iface\\""
\t\t\t[ -n "$fwd_ifaces" ] && rule="oifname { ${fwd_ifaces// /, } } $rule"
\t\t\techo "$rule" >> "$FW_PATH/forward.nft"
\t\t\tnft insert rule inet fw4 forward "$rule"

\t\t\trule="oifname $iface counter accept comment \\"!fw4: Accept ZeroTier output forward $iface\\""
\t\t\t[ -n "$fwd_ifaces" ] && rule="iifname { ${fwd_ifaces// /, } } $rule"
\t\t\techo "$rule" >> "$FW_PATH/forward.nft"
\t\t\tnft insert rule inet fw4 forward "$rule"
"""
new_forward = """\t\t\tif ! grep -q "$iface" "$FW_PATH/forward.nft" 2>"/dev/null"; then
\t\t\t\tfwd_ifaces="$(uci -q get zerotier."$network_cfg".fw_forward_ifaces)"
\t\t\t\trule="iifname $iface counter accept comment \\"!fw4: Accept ZeroTier input forward $iface\\""
\t\t\t\t[ -n "$fwd_ifaces" ] && rule="oifname { ${fwd_ifaces// /, } } $rule"
\t\t\t\techo "$rule" >> "$FW_PATH/forward.nft"
\t\t\t\tnft insert rule inet fw4 forward "$rule"

\t\t\t\trule="oifname $iface counter accept comment \\"!fw4: Accept ZeroTier output forward $iface\\""
\t\t\t\t[ -n "$fwd_ifaces" ] && rule="iifname { ${fwd_ifaces// /, } } $rule"
\t\t\t\techo "$rule" >> "$FW_PATH/forward.nft"
\t\t\t\tnft insert rule inet fw4 forward "$rule"
\t\t\tfi
"""
replace_once(fw4, old_forward, new_forward, "independent forward rule generation")

old_masq = """\t\t\tgrep -q "$iface" "$FW_PATH/srcnat.nft" 2>"/dev/null" && continue
\t\t\tmasq_ifaces="$(uci -q get zerotier."$network_cfg".fw_masq_ifaces)"
\t\t\trule="oifname $iface counter masquerade comment \\"!fw4: Masquerade ZeroTier traffic $iface\\""
\t\t\t[ -n "$masq_ifaces" ] && rule="iifname { ${masq_ifaces// /, } } $rule"
\t\t\techo "$rule" >> "$FW_PATH/srcnat.nft"
\t\t\tnft insert rule inet fw4 srcnat "$rule"
"""
new_masq = """\t\t\tif ! grep -q "$iface" "$FW_PATH/srcnat.nft" 2>"/dev/null"; then
\t\t\t\tmasq_ifaces="$(uci -q get zerotier."$network_cfg".fw_masq_ifaces)"
\t\t\t\trule="oifname $iface counter masquerade comment \\"!fw4: Masquerade ZeroTier traffic $iface\\""
\t\t\t\t[ -n "$masq_ifaces" ] && rule="iifname { ${masq_ifaces// /, } } $rule"
\t\t\t\techo "$rule" >> "$FW_PATH/srcnat.nft"
\t\t\t\tnft insert rule inet fw4 srcnat "$rule"
\t\t\tfi
"""
replace_once(fw4, old_masq, new_masq, "independent masquerade rule generation")

init_text = init.read_text(encoding="utf-8")
fw_text = fw4.read_text(encoding="utf-8")
if 'rm -rf "${CONFIG_PATH}" "${RUN_PATH}"' in init_text:
    raise SystemExit("[ZeroTier] stop_service still deletes persistent CONFIG_PATH")
if 'Keep the ZeroTier state directory persistent' not in init_text:
    raise SystemExit("[ZeroTier] persistent CONFIG_PATH guard was not applied")
if 'touch "$FW_PATH/input.nft" "$FW_PATH/srcnat.nft" "$FW_PATH/forward.nft"' not in fw_text:
    raise SystemExit("[ZeroTier] fw4 include placeholders were not applied")
if 'grep -q "$iface" "$FW_PATH/forward.nft" 2>"/dev/null" && continue' in fw_text:
    raise SystemExit("[ZeroTier] forward generation still skips later firewall features")
if 'grep -q "$iface" "$FW_PATH/srcnat.nft" 2>"/dev/null" && continue' in fw_text:
    raise SystemExit("[ZeroTier] masquerade generation still uses cross-feature continue")
print("[ZeroTier] runtime patch verification: PASS")
