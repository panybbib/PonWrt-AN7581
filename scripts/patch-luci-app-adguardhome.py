#!/usr/bin/env python3
"""Patch the pinned kenzok8 luci-app-adguardhome source before package indexing.

The package is fetched from a fixed upstream commit by
replace-luci-app-adguardhome.sh. Keep these fixes here so every firmware branch
receives the same reviewed runtime/UI behavior without carrying a fork.
"""
from pathlib import Path
import re
import subprocess
import tempfile
import sys


def replace_once(path: Path, old: str, new: str, label: str) -> None:
    data = path.read_text(encoding="utf-8")
    old_count = data.count(old)
    new_count = data.count(new)
    if old_count == 0 and (new_count == 1 or new == ""):
        print(f"[AdGuardHome] {label}: already patched")
        return
    if old_count != 1:
        raise SystemExit(
            f"[AdGuardHome] {label}: expected one original block, found {old_count}"
        )
    path.write_text(data.replace(old, new, 1), encoding="utf-8")
    print(f"[AdGuardHome] {label}: patched")


def patch_stop_forward_dnsmasq(path: Path) -> None:
    data = path.read_text(encoding="utf-8")
    marker = 'needle="server=\'$addr\'"'
    if marker in data:
        if "uci -q del_list dhcp.@dnsmasq[0].server=" not in data:
            raise SystemExit(
                "[AdGuardHome] stop_forward_dnsmasq(): partial/unknown patched state"
            )
        print("[AdGuardHome] stop_forward_dnsmasq(): already patched")
        return

    pattern = re.compile(r"(?ms)^stop_forward_dnsmasq\(\)\n\{\n.*?^\}\n")
    matches = list(pattern.finditer(data))
    if len(matches) != 1:
        raise SystemExit(
            f"[AdGuardHome] expected one stop_forward_dnsmasq() function; found {len(matches)}"
        )

    replacement = """stop_forward_dnsmasq()
{
\tlocal OLD_PORT="$1"
\tlocal addr="127.0.0.1#$OLD_PORT"
\tlocal before after needle

\t# Inspect every server-list entry; uci get may return only one list value.
\tneedle="server='$addr'"
\tbefore="$(uci -q show dhcp 2>/dev/null | grep -F 'dhcp.@dnsmasq[0].server=' || true)"

\twhile :; do
\t\tlocal current
\t\tcurrent="$(uci -q show dhcp 2>/dev/null | grep -F 'dhcp.@dnsmasq[0].server=' || true)"
\t\tprintf '%s\\n' "$current" | grep -Fq "$needle" || break
\t\tuci -q del_list dhcp.@dnsmasq[0].server="$addr" 2>/dev/null || break
\t\tafter="$(uci -q show dhcp 2>/dev/null | grep -F 'dhcp.@dnsmasq[0].server=' || true)"
\t\t[ "$after" = "$current" ] && break
\tdone

\tafter="$(uci -q show dhcp 2>/dev/null | grep -F 'dhcp.@dnsmasq[0].server=' || true)"
\t[ "$before" = "$after" ] && return 0

\tif [ -z "$after" ]; then
\t\tuci -q set dhcp.@dnsmasq[0].resolvfile=/tmp/resolv.conf.d/resolv.conf.auto 2>/dev/null
\t\tuci -q delete dhcp.@dnsmasq[0].noresolv 2>/dev/null
\tfi
\tuci commit dhcp
\t/etc/init.d/dnsmasq restart
}
"""
    data = data[:matches[0].start()] + replacement + data[matches[0].end():]
    path.write_text(data, encoding="utf-8")
    print("[AdGuardHome] stop_forward_dnsmasq(): patched")



def patch_exchange_yaml_status(init_path: Path, base_path: Path,
                               controller_path: Path, overview_path: Path) -> None:
    """Fix nested YAML path updates and effective redirect status."""
    init_text = init_path.read_text(encoding="utf-8")
    replacement = r'''config_editor()
{
	local yaml="$1" value="${2:-}" file="${3:-}" ro="${4:-}"
	[ -f "$file" ] || return 1
	if [ "$ro" = "1" ]; then
		awk -v dotted="$yaml" '
		BEGIN { n=split(dotted, seg, "."); depth=0 }
		{
			if (match($0,/[^ ]/)==0) next
			indent=RSTART-1; rest=substr($0,RSTART)
			if (match(rest,/^[A-Za-z0-9_-]+:/)==0) next
			key=substr(rest,1,RLENGTH-1)
			while (depth>0 && ind[depth]>=indent) depth--
			keys[++depth]=key; ind[depth]=indent
			ok=(depth==n)
			if (ok) for (i=1;i<=n;i++) if (keys[i]!=seg[i]) ok=0
			if (ok) {
				v=substr(rest,RLENGTH+1)
				sub(/^[ \t]*/,"",v); sub(/[ \t]+$/,"",v)
				print v; exit 0
			}
		}' "$file"
		return $?
	fi
	local tmp="$file.agh.$$" out="$file.agh.$$.out"
	cp -p "$file" "$tmp" || return 1
	if ! awk -v dotted="$yaml" -v val="$value" '
	BEGIN { n=split(dotted,seg,"."); depth=0; found=0 }
	{
		if (match($0,/[^ ]/)==0) { print; next }
		indent=RSTART-1; rest=substr($0,RSTART)
		if (match(rest,/^[A-Za-z0-9_-]+:/)==0) { print; next }
		key=substr(rest,1,RLENGTH-1)
		while (depth>0 && ind[depth]>=indent) depth--
		keys[++depth]=key; ind[depth]=indent
		ok=(depth==n)
		if (ok) for (i=1;i<=n;i++) if (keys[i]!=seg[i]) ok=0
		if (ok) { found++; print substr($0,1,indent) key ": " val }
		else print
	}
	END {
		if (found==0 && n==1) { print seg[1] ": " val; found=1 }
		if (found!=1) exit 2
	}' "$file" > "$out"; then
		rm -f "$tmp" "$out"
		logger -t AdGuardHome "config_editor: YAML path not unique: $yaml"
		return 1
	fi
	cat "$out" > "$tmp" || { rm -f "$tmp" "$out"; return 1; }
	rm -f "$out"; mv "$tmp" "$file"
}
'''
    pattern = re.compile(r"(?ms)^config_editor\(\)\n\{\n.*?^\}\n")
    matches = list(pattern.finditer(init_text))
    if len(matches) == 1:
        init_text = init_text[:matches[0].start()] + replacement + init_text[matches[0].end():]
        init_path.write_text(init_text, encoding="utf-8")
    elif 'split(dotted,seg,".")' not in init_text:
        raise SystemExit(f"[AdGuardHome] config_editor() count: {len(matches)}")
    # Make port exchange fail closed: verify the YAML write before changing dnsmasq.
    init_text = init_path.read_text(encoding="utf-8")
    old_swap = """\tconfig_editor "dns.port" "53" "$configpath"
\tuci set dhcp.@dnsmasq[0].port="$AdGuardHome_PORT"
\tuci commit dhcp
\t/etc/init.d/dnsmasq reload"""
    new_swap = """\tconfig_editor "dns.port" "53" "$configpath" || return 1
\tlocal verified_dns_port
\tverified_dns_port="$(config_editor "dns.port" "" "$configpath" "1")" || return 1
\t[ "$verified_dns_port" = "53" ] || return 1
\tuci set dhcp.@dnsmasq[0].port="$AdGuardHome_PORT" || return 1
\tuci commit dhcp || return 1
\t/etc/init.d/dnsmasq reload || return 1"""
    if old_swap in init_text:
        init_text = init_text.replace(old_swap, new_swap, 1)
        init_path.write_text(init_text, encoding="utf-8")
    elif new_swap not in init_text:
        raise SystemExit("[AdGuardHome] use_port53() exchange write block drift")

    # Regression test: pprof.port precedes dns.port in this fixture.
    with tempfile.TemporaryDirectory(prefix="agh-yaml-editor-test-") as tmpdir:
        test_file = Path(tmpdir) / "AdGuardHome.yaml"
        test_file.write_text(
            "http:\n"
            "  doh:\n"
            "    pprof:\n"
            "      port: 0\n"
            "  address: 0.0.0.0:3030\n"
            "dns:\n"
            "  port: 0\n"
            "users:\n"
            "  - name: admin\n"
            "    password: old-hash\n",
            encoding="utf-8",
        )
        shell = (
            replacement
            + "\ntest_file='" + str(test_file) + "'\n"
            + 'config_editor dns.port 53 "$test_file"\n'
            + 'config_editor users.password new-hash "$test_file"\n'
            + 'dns_port="$(config_editor dns.port "" "$test_file" 1)"\n'
            + 'user_pass="$(config_editor users.password "" "$test_file" 1)"\n'
            + '[ "$dns_port" = "53" ] && [ "$user_pass" = "new-hash" ]\n'
        )
        test_run = subprocess.run(
            ["/bin/sh", "-c", shell], capture_output=True, text=True, check=False
        )
        yaml_result = test_file.read_text(encoding="utf-8")
        if test_run.returncode != 0:
            raise SystemExit("[AdGuardHome] YAML editor fixture failed: " + test_run.stderr)
        if not re.search(r"(?m)^      port: 0$", yaml_result):
            raise SystemExit("[AdGuardHome] YAML editor changed http.doh.pprof.port")
        if not re.search(r"(?m)^  port: 53$", yaml_result):
            raise SystemExit("[AdGuardHome] YAML editor did not change dns.port")
        if not re.search(r"(?m)^    password: new-hash$", yaml_result):
            raise SystemExit("[AdGuardHome] YAML editor failed users.password path")
    print("[AdGuardHome] nested YAML path regression fixture passed")


    # The basic page must display dns.port, not http.pprof.port.
    base_text = base_path.read_text(encoding="utf-8")
    old = '''local port = luci.sys.exec("awk '/^  port:/{print $2;exit}' " .. configpath .. " 2>/dev/null")
if not port or port == "" then
	port = "?"
end'''
    new = '''local port = "?"
local yaml = fs.readfile(configpath) or ""
local in_dns = false
for line in yaml:gmatch("[^\\r\\n]+") do
	if line:match("^dns:%s*$") then
		in_dns = true
	elseif in_dns and line:match("^[^%s#]") then
		in_dns = false
	end
	if in_dns then
		local value = line:match("^  port:%s*(%S+)")
		if value then port = value; break end
	end
end'''
    if old in base_text:
        base_text = base_text.replace(old, new, 1)
        base_path.write_text(base_text, encoding="utf-8")
    elif 'line:match("^dns:%s*$")' not in base_text:
        raise SystemExit("[AdGuardHome] CBI port reader drift")

    # Run exchange before the generic dns.port=0 return; support repeat reloads.
    init_text = init_path.read_text(encoding="utf-8")
    old = '''	[ "$enabled" = "0" ] && return 1
	[ "$AdGuardHome_PORT" = "0" ] && return 1

	if [ "$redirect" = "redirect" ]; then
		set_iptable "$ipv6_server" "$tcp_server"
		echo -n "1" > /var/run/AdGredir
	elif [ "$redirect" = "dnsmasq-upstream" ]; then
		set_forward_dnsmasq "$AdGuardHome_PORT"
		echo -n "1" > /var/run/AdGredir
	elif [ "$redirect" = "exchange" ]; then
		# Swap AGH/dnsmasq ports even when dnsmasq currently has port=0.
		use_port53
		local active_dns_port
		active_dns_port="$(config_editor "dns.port" "" "$configpath" "1")"
		[ "$active_dns_port" = "53" ] && echo -n "1" > /var/run/AdGredir
	fi'''
    new = '''	[ "$enabled" = "0" ] && return 1
	if [ "$redirect" = "exchange" ]; then
		if use_port53; then
			local active_dns_port dnsmasq_port
			active_dns_port="$(config_editor "dns.port" "" "$configpath" "1")"
			dnsmasq_port="$(uci -q get dhcp.@dnsmasq[0].port 2>/dev/null)"
			[ -n "$dnsmasq_port" ] || dnsmasq_port="53"
			if [ "$active_dns_port" = "53" ] && [ "$dnsmasq_port" != "53" ]; then
				echo -n "1" > /var/run/AdGredir
				return 0
			fi
		fi
		echo -n "0" > /var/run/AdGredir
		logger -t AdGuardHome "exchange redirect not active: dns.port must be 53 and dnsmasq must not own 53"
		return 1
	fi
	[ "$AdGuardHome_PORT" = "0" ] && return 1
	if [ "$redirect" = "redirect" ]; then
		set_iptable "$ipv6_server" "$tcp_server"
		echo -n "1" > /var/run/AdGredir
	elif [ "$redirect" = "dnsmasq-upstream" ]; then
		set_forward_dnsmasq "$AdGuardHome_PORT"
		echo -n "1" > /var/run/AdGredir
	fi'''
    if old in init_text:
        init_path.write_text(init_text.replace(old, new, 1), encoding="utf-8")
    elif new not in init_text:
        raise SystemExit("[AdGuardHome] redirect block drift")

    # Overview status uses actual process, persistent enable flag, marker and DNS ports.
    controller = controller_path.read_text(encoding="utf-8")
    old = '''function act_status()
	local result = {}
	result.running = service_running()

	local redir = fs.readfile("/var/run/AdGredir")
	result.redirect = (redir == "1")

	http.prepare_content("application/json")
	http.write_json(result)
end
'''
    new = '''function act_status()
	local result = {}
	result.running = service_running()
	result.redirect_mode = uci:get("AdGuardHome", "AdGuardHome", "redirect") or "none"
	local enabled = uci:get("AdGuardHome", "AdGuardHome", "enabled") == "1"
	local marker = fs.readfile("/var/run/AdGredir") or "0"
	local configpath = uci:get("AdGuardHome", "AdGuardHome", "configpath") or "/etc/AdGuardHome.yaml"
	local yaml = fs.readfile(configpath) or ""
	local dns_port = "0"
	local in_dns = false
	for line in yaml:gmatch("[^\\r\\n]+") do
		if line:match("^dns:%s*$") then
			in_dns = true
		elseif in_dns and line:match("^[^%s#]") then
			in_dns = false
		end
		if in_dns then
			local value = line:match("^  port:%s*(%d+)")
			if value then dns_port = value; break end
		end
	end
	local dnsmasq_port = uci:get("dhcp", "@dnsmasq[0]", "port") or "53"
	local active = result.running and enabled and marker == "1"
	if result.redirect_mode == "exchange" then
		result.redirect = active and dns_port == "53" and dnsmasq_port ~= "53"
		result.redirect_detail = "AdGuardHome DNS 端口：" .. dns_port .. "；dnsmasq DNS 端口：" .. dnsmasq_port
	elseif result.redirect_mode == "dnsmasq-upstream" then
		local target = "127.0.0.1#" .. dns_port
		local found = false
		local servers = uci:get_list("dhcp", "@dnsmasq[0]", "server") or {}
		for _, server in ipairs(servers) do
			if server == target then found = true; break end
		end
		result.redirect = active and dns_port ~= "0" and found
		result.redirect_detail = found and ("dnsmasq 上游：" .. target) or ("dnsmasq 未配置上游：" .. target)
	elseif result.redirect_mode == "redirect" then
		result.redirect = active and dns_port ~= "0"
		result.redirect_detail = "AdGuardHome DNS 端口：" .. dns_port .. "；53 端口透明转发"
	else
		result.redirect = false
		result.redirect_detail = "未启用重定向"
	end
	http.prepare_content("application/json")
	http.write_json(result)
end
'''
    if old in controller:
        controller_path.write_text(controller.replace(old, new, 1), encoding="utf-8")
    elif "result.redirect_mode = uci:get" not in controller:
        raise SystemExit("[AdGuardHome] controller status block drift")

    # Preserve the user's selected mode in amber when not active, instead of
    # replacing it with the misleading generic "not redirected" label.
    overview = overview_path.read_text(encoding="utf-8")
    old = '''		// redirect
		if (data.redirect) {
			elRedir.innerHTML = '<span class="adg-ov-dot ok"></span><%= redirect_text %>';
		} else {
			elRedir.innerHTML = '<span class="adg-ov-dot warn"></span><%:未重定向%>';
		}'''
    new = '''		// Configured mode and effective runtime state are reported separately.
		if (data.redirect) {
			elRedir.innerHTML = '<span class="adg-ov-dot ok"></span><%= redirect_text %>';
		} else if (data.redirect_mode && data.redirect_mode !== 'none') {
			elRedir.innerHTML = '<span class="adg-ov-dot warn"></span><%:未生效%>（<%= redirect_text %>）';
		} else {
			elRedir.innerHTML = '<span class="adg-ov-dot warn"></span><%:未启用%>';
		}
		if (elRedir) elRedir.title = data.redirect_detail || '';'''
    if old in overview:
        overview_path.write_text(overview.replace(old, new, 1), encoding="utf-8")
    elif "data.redirect_mode && data.redirect_mode !== 'none'" not in overview:
        raise SystemExit("[AdGuardHome] overview paint block drift")

    shell_syntax = subprocess.run(
        ["/bin/sh", "-n", str(init_path)], capture_output=True, text=True, check=False
    )
    if shell_syntax.returncode != 0:
        raise SystemExit("[AdGuardHome] generated init script shell syntax error: " + shell_syntax.stderr)
    init_text = init_path.read_text(encoding="utf-8")
    if 'split(dotted,seg,".")' not in init_text:
        raise SystemExit("[AdGuardHome] nested YAML writer verification failed")
    if init_text.find('if [ "$redirect" = "exchange" ]; then') > init_text.find('[ "$AdGuardHome_PORT" = "0" ] && return 1'):
        raise SystemExit("[AdGuardHome] exchange still follows zero-port guard")
    if "result.redirect_mode = uci:get" not in controller_path.read_text(encoding="utf-8"):
        raise SystemExit("[AdGuardHome] status API verification failed")
    if "data.redirect_mode && data.redirect_mode !== 'none'" not in overview_path.read_text(encoding="utf-8"):
        raise SystemExit("[AdGuardHome] overview verification failed")
    print("[AdGuardHome] nested YAML paths, exchange lifecycle and overview verified")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch-luci-app-adguardhome.py <path-to-init-script>")

    init_path = Path(sys.argv[1])
    if not init_path.is_file():
        raise SystemExit(f"AdGuardHome init script not found: {init_path}")

    package_dir = next(
        (parent for parent in init_path.parents
         if parent.name == "luci-app-adguardhome" and (parent / "Makefile").is_file()),
        None,
    )
    if package_dir is None:
        raise SystemExit(
            "cannot locate luci-app-adguardhome package root above the init script"
        )

    base_path = package_dir / "luasrc/model/cbi/AdGuardHome/base.lua"
    overview_path = package_dir / "luasrc/view/AdGuardHome/overview.htm"
    controller_path = package_dir / "luasrc/controller/AdGuardHome.lua"
    for required in (base_path, overview_path, controller_path):
        if not required.is_file():
            raise SystemExit(f"required AdGuardHome source file not found: {required}")

    # Preserve the desired enabled state in UCI. Runtime process status belongs
    # on the dashboard and must not silently turn the CBI enabled flag off.
    replace_once(
        base_path,
        '''o.cfgvalue = function()
\treturn service_running() and "1" or "0"
end''',
        '''o.cfgvalue = function(self, section)
\treturn uci:get("AdGuardHome", section, "enabled") or "0"
end''',
        "enabled flag uses persistent UCI state",
    )

    # Keep old_* fields scalar UCI options, not DynamicList entries.
    for key in ("old_redirect", "old_port", "old_enabled"):
        replace_once(
            init_path,
            f'uci add_list AdGuardHome.@AdGuardHome[0].{key}="$'
            + ("redirect" if key == "old_redirect" else
               "AdGuardHome_PORT" if key == "old_port" else "enabled")
            + '" 2>/dev/null',
            f'uci set AdGuardHome.@AdGuardHome[0].{key}="$'
            + ("redirect" if key == "old_redirect" else
               "AdGuardHome_PORT" if key == "old_port" else "enabled")
            + '" 2>/dev/null',
            f"{key} remains a scalar UCI option",
        )

    # Do not report a redirect merely because the service start path was
    # entered. The marker is set only after a selected redirect mode is applied.
    replace_once(
        init_path,
        '''if [ "$enabled" = "1" ]; then
\t\techo -n "1" > /var/run/AdGredir
\telse
\t\techo -n "0" > /var/run/AdGredir
\tfi''',
        '''echo -n "0" > /var/run/AdGredir''',
        "redirect status starts as inactive",
    )

    exchange_marker = 'exchange redirect not active: dns.port must be 53'
    if exchange_marker not in init_path.read_text(encoding="utf-8"):
        # First replace the pinned upstream branch; the next helper expands it.
        replace_once(
            init_path,
            '''if [ "$redirect" = "redirect" ]; then
		set_iptable "$ipv6_server" "$tcp_server"
	elif [ "$redirect" = "dnsmasq-upstream" ]; then
		set_forward_dnsmasq "$AdGuardHome_PORT"
	elif [ "$redirect" = "exchange" ] && [ "$(uci get dhcp.@dnsmasq[0].port 2>/dev/null)" = "53" ]; then
		use_port53
	fi''',
            '''if [ "$redirect" = "redirect" ]; then
		set_iptable "$ipv6_server" "$tcp_server"
		echo -n "1" > /var/run/AdGredir
	elif [ "$redirect" = "dnsmasq-upstream" ]; then
		set_forward_dnsmasq "$AdGuardHome_PORT"
		echo -n "1" > /var/run/AdGredir
	elif [ "$redirect" = "exchange" ]; then
		# Swap AGH/dnsmasq ports even when dnsmasq currently has port=0.
		use_port53
		local active_dns_port
		active_dns_port="$(config_editor "dns.port" "" "$configpath" "1")"
		[ "$active_dns_port" = "53" ] && echo -n "1" > /var/run/AdGredir
	fi''',
            "exchange mode handles dnsmasq port=0",
        )
    else:
        print("[AdGuardHome] exchange mode: already patched")

    # AdGuardHome v1.0.1 treats -p as a no-op. Persist the LuCI management
    # port in YAML's bind_port instead of passing the obsolete CLI argument.
    replace_once(
        init_path,
        '''ADDITIONAL_ARGS="-c $configpath -w $workdir"
\tconfig_get httpport $CONFIGURATION httpport 3000
\tADDITIONAL_ARGS="$ADDITIONAL_ARGS -p $httpport"''',
        '''config_get httpport $CONFIGURATION httpport 3000
\t[ -f "$configpath" ] && config_editor "bind_port" "$httpport" "$configpath"
\tADDITIONAL_ARGS="-c $configpath -w $workdir"''',
        "remove obsolete AdGuardHome -p argument",
    )

    patch_stop_forward_dnsmasq(init_path)
    patch_exchange_yaml_status(init_path, base_path, controller_path, overview_path)

    # Remove the stale hard-coded 5553 navigation hint from the overview card.
    replace_once(
        overview_path,
        '''\t\t\t<div class="sub" id="adg-ov-redir-sub">
\t\t\t\t<%:配置「基础设置 → 5553 重定向」%>
\t\t\t</div>
''',
        "",
        "remove stale 5553 redirect hint",
    )
    replace_once(
        overview_path,
        "\tvar elRedirSub  = document.getElementById('adg-ov-redir-sub');\n",
        "",
        "remove unused redirect hint binding",
    )

    # Fail closed if any requested repair is missing from the resulting source.
    init_text = init_path.read_text(encoding="utf-8")
    base_text = base_path.read_text(encoding="utf-8")
    overview_text = overview_path.read_text(encoding="utf-8")
    required_checks = {
        "UCI-persistent enabled value": 'uci:get("AdGuardHome", section, "enabled") or "0"' in base_text,
        "scalar old_redirect": 'uci set AdGuardHome.@AdGuardHome[0].old_redirect="$redirect"' in init_text,
        "scalar old_port": 'uci set AdGuardHome.@AdGuardHome[0].old_port="$AdGuardHome_PORT"' in init_text,
        "scalar old_enabled": 'uci set AdGuardHome.@AdGuardHome[0].old_enabled="$enabled"' in init_text,
        "exchange port=0 path": 'if [ "$redirect" = "exchange" ]; then' in init_text,
        "redirect status set after apply": 'active_dns_port="$(config_editor "dns.port" "" "$configpath" "1")"' in init_text,
        "exchange YAML write checked": 'verified_dns_port="$(config_editor "dns.port" "" "$configpath" "1")" || return 1' in init_text,
        "exchange dnsmasq commit checked": 'uci commit dhcp || return 1' in init_text,
        "obsolete -p removed": 'ADDITIONAL_ARGS="$ADDITIONAL_ARGS -p $httpport"' not in init_text,
        "stale overview hint removed": "配置「基础设置 → 5553 重定向」" not in overview_text,
        "overview binding removed": "adg-ov-redir-sub" not in overview_text,
    }
    failed = [name for name, ok in required_checks.items() if not ok]
    if failed:
        raise SystemExit("[AdGuardHome] verification failed: " + ", ".join(failed))

    print("[AdGuardHome] nested YAML paths, exchange lifecycle and overview verified")


if __name__ == "__main__":
    main()
