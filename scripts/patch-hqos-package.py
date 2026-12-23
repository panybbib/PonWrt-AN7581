#!/usr/bin/env python3
"""Adapt upstream luci-app-hqos without any private Airoha/QWRT module dependency."""
from pathlib import Path
import argparse
import re
import sys

CPU_DEPENDENCIES = (
    "nftables-json",
    "kmod-nft-connlimit",
    "tc-full",
    "ip-full",
    "kmod-ifb",
    "kmod-sched-core",
    "kmod-sched-flower",
    "kmod-sched-connmark",
    "conntrack",
)
REQUIRED_FILES = (
    "Makefile",
    "htdocs/luci-static/resources/hqos.js",
    "htdocs/luci-static/resources/view/hqos.js",
    "po/zh_Hans/hqos.po",
    "root/etc/config/hqos",
    "root/etc/hotplug.d/iface/95-hqos",
    "root/etc/init.d/hqos",
    "root/usr/lib/lua/hqos/cpu.lua",
    "root/usr/lib/lua/hqos/interface.lua",
    "root/usr/lib/lua/hqos/manager.lua",
    "root/usr/lib/lua/hqos/mtk.lua",
    "root/usr/lib/lua/hqos/qca.lua",
    "root/usr/lib/lua/hqos/uplink.lua",
    "root/usr/libexec/rpcd/hqos",
    "root/usr/sbin/hqos",
    "root/usr/share/luci/menu.d/luci-app-hqos.json",
    "root/usr/share/rpcd/acl.d/luci-app-hqos.json",
)
OLD_BACKENDS = """local backends = {['mtk-ppe']=require 'hqos.mtk', ['airoha-ppe']=require 'hqos.airoha', ['qca-ppe']=require 'hqos.qca', cpu=require 'hqos.cpu'}
local backend
local function select_backend(cursor, name)
 name=name or cursor:get('hqos','global','backend') or 'auto'
 if name=='auto' then
  if backends['qca-ppe'].probe() then name='qca-ppe'
  elseif backends['airoha-ppe'].probe() then name='airoha-ppe'
  elseif backends['mtk-ppe'].probe() then name='mtk-ppe'
  else name='cpu' end
 end
 return assert(backends[name], 'Unsupported QoS backend')
end"""
NEW_BACKENDS = """local backends = {['mtk-ppe']=require 'hqos.mtk', ['airoha-tc']=require 'hqos.airoha_tc', ['qca-ppe']=require 'hqos.qca', cpu=require 'hqos.cpu'}
local backend
local function select_backend(cursor, name)
 name=name or cursor:get('hqos','global','backend') or 'auto'
 -- Migrate persisted choices from the removed closed-source backend.
 if name=='airoha-ppe' then name='auto' end
 if name=='auto' then
  if backends['qca-ppe'].probe() and backends['qca-ppe'].ready() then name='qca-ppe'
  elseif backends['mtk-ppe'].probe() and backends['mtk-ppe'].ready() then name='mtk-ppe'
  elseif backends['airoha-tc'].probe() and backends['airoha-tc'].ready() then name='airoha-tc'
  else name='cpu' end
 end
 return assert(backends[name], 'Unsupported QoS backend')
end"""
OLD_READY_ASSERT = """ assert(backend.ready(), backend.name=='cpu' and 'Disable hardware flow offloading; CPU QoS supports software Flow Offloading' or 'Enable native PPE hardware flow offload first')"""
NEW_READY_ASSERT = """ assert(backend.ready(), backend.name=='cpu' and 'CPU/IFB backend is unavailable' or (backend.reason and backend.reason() or 'Selected QoS hardware backend is not ready'))"""

def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit("ERROR: " + message)

def replace_once(text: str, old: str, new: str, label: str) -> str:
    count = text.count(old)
    if count == 1:
        return text.replace(old, new, 1)
    if count == 0 and new in text:
        return text
    raise SystemExit(f"ERROR: {label} anchor mismatch (old={count}, new_present={new in text})")

def strip_private_bsp_guard(makefile: str) -> str:
    old = """ifneq ($(shell grep -q '^define KernelPackage/airoha-an7581-ppe$$' $(TOPDIR)/package/kernel/linux/modules/netdevices.mk && echo y),)
LUCI_DEPENDS+=+TARGET_airoha_an7581:kmod-airoha-an7581-ppe
endif"""
    makefile = makefile.replace(old + "\n", "").replace(old, "")
    marker = "# Detect the optional AN7581 BSP PPE module"
    start = makefile.find(marker)
    if start >= 0:
        end = makefile.find("\nendif", start)
        require(end >= 0, "unterminated legacy external BSP dependency guard")
        makefile = makefile[:start] + makefile[end + len("\nendif"):]
    require("kmod-airoha-an7581-ppe" not in makefile,
            "private kmod-airoha-an7581-ppe dependency remains in HQoS Makefile")
    # The open-source AN7581 route uses the in-tree HTB and ETS TC callbacks.
    if "TARGET_airoha_an7581:kmod-sched-ets" not in makefile:
        anchor = "+kmod-sched-core"
        require(anchor in makefile, "HQoS Makefile lacks kmod-sched-core")
        makefile = makefile.replace(anchor, anchor + " +TARGET_airoha_an7581:kmod-sched-ets", 1)
    return makefile

def adapt_cpu_backend(package: Path) -> None:
    path = package / "root/usr/lib/lua/hqos/cpu.lua"
    text = path.read_text(encoding="utf-8")
    if "local uci = require 'uci'" not in text:
        text = text.replace("local fs, json = require 'nixio.fs', require 'luci.jsonc'\n",
                            "local fs, json = require 'nixio.fs', require 'luci.jsonc'\nlocal uci = require 'uci'\n", 1)
    old_ready = """function M.ready()
 if nss_ecm() and not nss_clients() then return false end
 -- Judge the live flowtable, not a hardware checkbox on incapable boards.
 local tables=read('nft -j list ruleset')
 if type(tables.nftables)~='table' then return false end
 for _, o in ipairs(tables.nftables or {}) do
  if o.flowtable then
   for _, flag in ipairs(o.flowtable.flags or {}) do
    if flag=='offload' then return false end
   end
  end
 end
 local mtk=require 'hqos.mtk'
 local airoha=require 'hqos.airoha'
 if mtk.probe() and mtk.ready() then return false end
 if airoha.probe() and airoha.ready() then return false end
 return true
end"""
    new_ready = """local function hardware_flowtable_offload()
 local tables=read('nft -j list ruleset')
 if type(tables.nftables)~='table' then return nil end
 for _, o in ipairs(tables.nftables or {}) do
  if o.flowtable then
   for _, flag in ipairs(o.flowtable.flags or {}) do
    if flag=='offload' then return true end
   end
  end
 end
 return false
end
local function reload_firewall()
 assert(os.execute('/etc/init.d/firewall reload >/var/run/hqos-firewall-reload.log 2>&1')==0,
  'Cannot reload firewall while switching HQoS to CPU/IFB')
end
local function restore_firewall_hw_offload(snapshot)
 if not snapshot or not snapshot.changed then return end
 local cursor=uci.cursor()
 for _, item in ipairs(snapshot.defaults or {}) do
  if item.value==nil then
   cursor:delete('firewall',item.section,'flow_offloading_hw')
  else
   cursor:set('firewall',item.section,'flow_offloading_hw',item.value)
  end
 end
 assert(cursor:commit('firewall'),'Cannot restore firewall flow_offloading_hw setting')
 reload_firewall()
end
local function disable_firewall_hw_offload()
 -- Never change firewall UCI or reload firewall from HQoS. CPU/IFB is
 -- available only when hardware flowtable offload was disabled explicitly.
 local active=hardware_flowtable_offload()
 assert(active==false,'CPU/IFB HQoS is blocked while hardware flow offload is enabled')
 return {defaults={},changed=false}
end
function M.ready()
 -- Do not activate CPU/IFB while hardware flow offload is enabled.
 -- This profile deliberately keeps AN7581 PPE flow offload active.
 return fs.access('/sbin/tc') and fs.access('/sbin/ip') and hardware_flowtable_offload()==false
end"""
    text = replace_once(text, old_ready, new_ready, "CPU backend readiness")

    old_snapshot = """function M.snapshot()
 assert(M.ready(),'CPU QoS requires software forwarding; disable hardware flow offloading')
 assert(not fs.access('/sys/class/net/'..updev) and not fs.access('/sys/class/net/'..downdev),
  'CPU QoS IFB devices are already in use')
 local s={devices={},selection=selection()}
 if s.selection.side=='uplink' then require('hqos.uplink').available() end
 local all={}
 for _, dev in ipairs(devices()) do all[dev]=true end
 if s.selection.side=='uplink' then
  for _, dev in ipairs(s.selection.lan_ports) do all[dev]=true end
 end
 local names={}
 for dev in pairs(all) do names[#names+1]=dev end
 table.sort(names)
 for _, dev in ipairs(names) do
  local clsact=false
  for _, q in ipairs(read('tc -j qdisc show dev '..quote(dev))) do
   assert(q.kind~='ingress','LAN ingress qdisc belongs to another service: '..dev)
   if q.kind=='clsact' then clsact=true end
  end
  for _, direction in ipairs({'ingress','egress'}) do
   for _, f in ipairs(read('tc -j filter show dev '..quote(dev)..' '..direction)) do
    for _, pref in ipairs(priorities(s,dev,direction)) do
     assert(f.pref~=pref,'CPU QoS filter priorities already in use: '..dev)
    end
   end
  end
  s.devices[#s.devices+1]={name=dev,created_clsact=not clsact}
 end
 return s
end"""
    new_snapshot = """function M.snapshot()
 assert(M.ready(),'CPU/IFB requires tc and ip-full')
 local s={devices={},selection=selection()}
 local ok, err=pcall(function()
  -- Keep PPE hardware flow offload enabled while HQoS is stopped. When
  -- CPU/IFB is selected, temporarily disable only flow_offloading_hw so
  -- routed packets traverse the software classifiers; restore the exact
  -- previous UCI values when HQoS is stopped or rolled back.
  s.firewall=disable_firewall_hw_offload()
  assert(not fs.access('/sys/class/net/'..updev) and not fs.access('/sys/class/net/'..downdev),
   'CPU QoS IFB devices are already in use')
  if s.selection.side=='uplink' then require('hqos.uplink').available() end
  local all={}
  for _, dev in ipairs(devices()) do all[dev]=true end
  if s.selection.side=='uplink' then
   for _, dev in ipairs(s.selection.lan_ports) do all[dev]=true end
  end
  local names={}
  for dev in pairs(all) do names[#names+1]=dev end
  table.sort(names)
  for _, dev in ipairs(names) do
   local clsact=false
   for _, q in ipairs(read('tc -j qdisc show dev '..quote(dev))) do
    assert(q.kind~='ingress','LAN ingress qdisc belongs to another service: '..dev)
    if q.kind=='clsact' then clsact=true end
   end
   for _, direction in ipairs({'ingress','egress'}) do
    for _, f in ipairs(read('tc -j filter show dev '..quote(dev)..' '..direction)) do
     for _, pref in ipairs(priorities(s,dev,direction)) do
      assert(f.pref~=pref,'CPU QoS filter priorities already in use: '..dev)
     end
    end
   end
   s.devices[#s.devices+1]={name=dev,created_clsact=not clsact}
  end
 end)
 if not ok then
  pcall(restore_firewall_hw_offload,s.firewall)
  error(err,0)
 end
 return s
end"""
    text = replace_once(text, old_snapshot, new_snapshot, "CPU backend snapshot")

    old_restore = """function M.restore(s)
 clean(s)
 if s.selection and s.selection.side=='uplink' then require('hqos.uplink').clear() end
 for _, d in ipairs(s.devices) do
  if d.created_clsact and fs.access('/sys/class/net/'..d.name) and
   #read('tc -j filter show dev '..quote(d.name)..' ingress')==0 and
   #read('tc -j filter show dev '..quote(d.name)..' egress')==0 then
   -- Leave a clsact alone if another service added filters since our snapshot.
   for _, q in ipairs(read('tc -j qdisc show dev '..quote(d.name))) do
    if q.kind=='clsact' then tc('qdisc del dev '..quote(d.name)..' clsact') end
   end
  end
 end
 if nss_ecm() and nss_clients() then set_nss_clients({}) end
end"""
    new_restore = """function M.restore(s)
 clean(s)
 if s.selection and s.selection.side=='uplink' then require('hqos.uplink').clear() end
 for _, d in ipairs(s.devices or {}) do
  if d.created_clsact and fs.access('/sys/class/net/'..d.name) and
   #read('tc -j filter show dev '..quote(d.name)..' ingress')==0 and
   #read('tc -j filter show dev '..quote(d.name)..' egress')==0 then
   -- Leave a clsact alone if another service added filters since our snapshot.
   for _, q in ipairs(read('tc -j qdisc show dev '..quote(d.name))) do
    if q.kind=='clsact' then tc('qdisc del dev '..quote(d.name)..' clsact') end
   end
  end
 end
 if nss_ecm() and nss_clients() then set_nss_clients({}) end
 restore_firewall_hw_offload(s.firewall)
end"""
    text = replace_once(text, old_restore, new_restore, "CPU backend restore")

    old_assert = "assert(M.ready(),'Disable hardware flow offloading before using CPU QoS')"
    new_assert = "assert(M.ready(),'CPU/IFB requires tc and ip-full')\n assert(hardware_flowtable_offload()==false,'CPU/IFB requires hardware flowtable offload to be disabled')"
    text = replace_once(text, old_assert, new_assert, "CPU backend apply")
    old_live = """function M.live_clients(clients)
 local resolved, current=pcall(selection)
 if not resolved then return {} end
 if not M.ready() then return {} end"""
    new_live = """function M.live_clients(clients)
 if hardware_flowtable_offload() ~= false then return {} end
 local resolved, current=pcall(selection)
 if not resolved then return {} end
 if not M.ready() then return {} end"""
    text = replace_once(text, old_live, new_live, "CPU backend live hardware-offload guard")
    path.write_text(text, encoding="utf-8")

def adapt_manager(package: Path) -> None:
    path = package / "root/usr/lib/lua/hqos/manager.lua"
    text = path.read_text(encoding="utf-8")
    text = replace_once(text, OLD_BACKENDS, NEW_BACKENDS, "backend registration/auto-selection")
    text = replace_once(text, OLD_READY_ASSERT, NEW_READY_ASSERT, "backend readiness error")
    old_backup = """ if backup and backup.backend~=backend.name then
  backends[backup.backend].restore(backup.snapshot)
  fs.unlink(backup_path); backup=nil
 end"""
    new_backup = """ if backup and backup.backend~=backend.name then
  local previous_backend=backends[backup.backend]
  if previous_backend and previous_backend.restore then
   previous_backend.restore(backup.snapshot)
  elseif backup.backend=='airoha-ppe' then
   -- The old closed-source module is no longer shipped. A firmware reboot
   -- resets its volatile QDMA programming; never attempt its removed sysfs ABI.
  else
   error('Cannot restore unknown previous HQoS backend: '..tostring(backup.backend))
  end
  fs.unlink(backup_path); backup=nil
 end"""
    text = replace_once(text, old_backup, new_backup, "legacy private backend rollback migration")
    # If an automatically selected Airoha TC policy exceeds the small QDMA
    # channel budget, select the software backend before taking any snapshot.
    old_limit = """ assert(rates <= cap.max_clients, 'QoS client capacity exceeded')
 assert(#clients <= 256, 'Too many client policies')
 return clients"""
    new_limit = """ if rates > cap.max_clients and backend.name=='airoha-tc' and (cursor:get('hqos','global','backend')=='auto' or cursor:get('hqos','global','backend')=='airoha-ppe') then
  backend=backends.cpu
  if backend.configure then backend.configure(cursor) end
  cap=assert(backend.probe(),'CPU/IFB backend is unavailable')
  assert(backend.ready(),'CPU/IFB requires tc and ip-full')
 end
 assert(rates <= cap.max_clients, 'QoS client capacity exceeded')
 assert(#clients <= 256, 'Too many client policies')
 return clients"""
    text = replace_once(text, old_limit, new_limit, "QDMA channel capacity fallback")

    marker = " s.enabled=cursor:get('hqos','global','enabled')=='1'"
    diagnostic = " s.airoha_tc=backends['airoha-tc'].status()\n"
    if diagnostic not in text:
        require(text.count(marker) == 1, "HQoS status insertion anchor mismatch")
        text = text.replace(marker, diagnostic + marker, 1)

    old_apply = """ local previous = load(state_path) or {clients={}}
 local ok, err = pcall(program,clients)
 if not ok then
  backend=select_backend(cursor,previous.backend)
  if backend.configure then backend.configure(cursor,previous.interface or 'lan') end
  local restored, why = pcall(program,previous.clients or {})
  local state = load(state_path) or {running=false}
  state.error = tostring(err)
  if not restored then state.running=false; state.error=state.error .. '; rollback failed: ' .. tostring(why) end
  save(state_path,state)
  error(state.error,0)
 end
 return M.status()"""
    new_apply = """ local previous = load(state_path) or {clients={}}
 local requested_backend=cursor:get('hqos','global','backend') or 'auto'
 local attempted_backend=backend.name
 local ok, err = pcall(program,clients)
 if not ok and requested_backend=='auto' and attempted_backend=='airoha-tc' then
  local reason=tostring(err)
  local failed_backup=load(backup_path)
  if failed_backup and failed_backup.backend==attempted_backend then
   local restored, why=pcall(backends[attempted_backend].restore,failed_backup.snapshot)
   if not restored then
    local state=load(state_path) or {running=false}
    state.running=false; state.backend=attempted_backend
    state.error='Airoha TC failed and hardware rollback failed: '..tostring(why)
    save(state_path,state); error(state.error,0)
   end
  end
  fs.unlink(backup_path)
  backend=backends.cpu
  if backend.configure then backend.configure(cursor,cursor:get('hqos','global','interface')) end
  local cpu_ready,cpu_reason=backend.ready()
  if not cpu_ready then
   local state=load(state_path) or {running=false}
   state.running=false; state.backend='cpu'; state.fallback_from=attempted_backend
   state.fallback_reason=reason
   state.error='Airoha TC rejected the hardware policy: '..reason..'; CPU/IFB fallback is unavailable: '..tostring(cpu_reason)
   save(state_path,state); error(state.error,0)
  end
  local cpu_ok,cpu_err=pcall(program,clients)
  if not cpu_ok then
   local state=load(state_path) or {running=false}
   state.running=false; state.backend='cpu'; state.fallback_from=attempted_backend
   state.fallback_reason=reason
   state.error='Airoha TC rejected the hardware policy: '..reason..'; CPU/IFB fallback failed: '..tostring(cpu_err)
   save(state_path,state); error(state.error,0)
  end
  local state=load(state_path) or {running=false}
  state.backend='cpu'; state.fallback_from=attempted_backend
  state.fallback_reason=reason; state.error=nil
  save(state_path,state)
  return M.status()
 end
 if not ok then
  backend=select_backend(cursor,previous.backend)
  if backend.configure then backend.configure(cursor,previous.interface or 'lan') end
  local restored, why = pcall(program,previous.clients or {})
  local state = load(state_path) or {running=false}
  state.error = tostring(err)
  if not restored then state.running=false; state.error=state.error .. '; rollback failed: ' .. tostring(why) end
  save(state_path,state)
  error(state.error,0)
 end
 return M.status()"""
    text = replace_once(text, old_apply, new_apply, "automatic Airoha-to-CPU fallback")
    path.write_text(text, encoding="utf-8")


def adapt_view(package: Path) -> None:
    path = package / "htdocs/luci-static/resources/view/hqos.js"
    text = path.read_text(encoding="utf-8")
    text = replace_once(
        text,
        "o.value('airoha-ppe', _('Airoha PPE / QDMA'));",
        "o.value('airoha-tc', _('Airoha Linux HTB / ETS (candidate)'));",
        "Airoha backend selector"
    )
    text = replace_once(
        text,
        "o.value('cpu', _('CPU / Software Flow Offloading'));",
        "o.value('cpu', _('CPU / IFB (temporary software forwarding)'));",
        "CPU backend selector"
    )
    text = replace_once(
        text,
        "_('Limit clients by MAC address with hardware queues or CPU shaping. CPU mode supports software Flow Offloading; disable hardware offloading. Unconfigured clients bypass CPU shaping. IPv4 and IPv6 share each direction limit. Rates are in kbps; 0 means unlimited.')",
        "_('Limit clients by MAC address. Airoha HTB/ETS is a hardware candidate and is selected only when the driver accepts the per-MAC classifier in hardware. Unsupported directions or classifiers fall back to CPU/IFB. CPU/IFB cannot run while hardware flow offload is enabled. Unconfigured clients bypass shaping. IPv4 and IPv6 share each direction limit. Rates are in kbps; 0 means unlimited.')",
        "HQoS page introduction"
    )
    text = replace_once(
        text,
        "o.description = _('Automatic prefers supported hardware, otherwise CPU. CPU mode shapes the selected interface and requires exclusive use of its IFB devices.');",
        "o.description = _('Automatic tests hardware classification and queue allocation when policies are applied. If any configured direction is unsupported or not accepted in hardware, CPU/IFB is used. CPU/IFB is unavailable while hardware flow offload is enabled.');",
        "HQoS backend description"
    )
    old_engine = """function updateEngine(state) {
\t\t\tstatus = state;
\t\t\tif (engineNode) {
\t\t\t\tvar idle = state.enabled && state.configured_clients === 0 && !state.running && !state.error;
\t\t\t\tengineNode.textContent = state.running ? _('Running') : idle ? _('Enabled, waiting for client rules') : state.enabled === false ? _('Disabled') : _('Not running');
\t\t\t\tengineNode.style.color = state.running ? '#28a745' : idle ? '#b7791f' : state.enabled === false ? '#666' : '#dc3545';
\t\t\t\tengineHint.textContent = idle ? _('Add a client rule and save & apply to start limiting traffic. No rate queues or connection limits are active yet.') : '';
\t\t\t\tengineHint.style.display = idle ? '' : 'none';
\t\t\t}
\t\t}"""
    new_engine = """function updateEngine(state) {
\t\t\tstatus = state;
\t\t\tif (engineNode) {
\t\t\t\tvar idle = state.enabled && state.configured_clients === 0 && !state.running && !state.error;
\t\t\t\tvar notes = [];
\t\t\t\tif (idle) notes.push(_('Add a client rule and save & apply to start limiting traffic. No rate queues or connection limits are active yet.'));
\t\t\t\tif (state.fallback_from)
\t\t\t\t\tnotes.push(_('Hardware backend rejected; CPU/IFB fallback is active. Reason: %s').format(state.fallback_reason || _('not reported')));
\t\t\t\tif (state.error) notes.push(_('QoS error: %s').format(state.error));
\t\t\t\tif (state.airoha_tc && state.airoha_tc.reason && !state.fallback_from)
\t\t\t\t\tnotes.push(_('Airoha TC probe: %s').format(state.airoha_tc.reason));
\t\t\t\tengineNode.textContent = state.running ? _('Running') : idle ? _('Enabled, waiting for client rules') : state.enabled === false ? _('Disabled') : _('Not running');
\t\t\t\tengineNode.style.color = state.running ? '#28a745' : idle ? '#b7791f' : state.enabled === false ? '#666' : '#dc3545';
\t\t\t\tengineHint.textContent = notes.join(' ');
\t\t\t\tengineHint.style.display = notes.length ? '' : 'none';
\t\t\t}
\t\t}"""
    text = replace_once(text, old_engine, new_engine, "HQoS visible fallback diagnostics")
    path.write_text(text, encoding="utf-8")

    po_path = package / "po/zh_Hans/hqos.po"
    po = po_path.read_text(encoding="utf-8")
    po = po.replace(
        'msgid "Airoha PPE / QDMA"\nmsgstr "Airoha PPE / QDMA"',
        'msgid "Airoha Linux HTB / ETS (candidate)"\nmsgstr "Airoha Linux HTB / ETS（候选）"'
    )
    po = po.replace(
        'msgid "CPU / Software Flow Offloading"\nmsgstr "CPU / 软件 Flow 加速"',
        'msgid "CPU / IFB (temporary software forwarding)"\nmsgstr "CPU / IFB（临时软件转发）"'
    )
    translations = (
        ("Airoha Linux HTB / ETS (candidate)", "Airoha Linux HTB / ETS（候选）"),
        ("CPU / IFB (temporary software forwarding)", "CPU / IFB（临时软件转发）"),
        ("Automatic tests hardware classification and queue allocation when policies are applied. If any configured direction is unsupported or not accepted in hardware, CPU/IFB is used. CPU/IFB cannot run while hardware flow offload is enabled.", "自动模式在应用策略时测试硬件分类和队列分配。若任一方向不受支持或硬件未接受分类规则，则回退到 CPU/IFB。硬件流量卸载启用时不允许使用 CPU/IFB。"),
        ("Limit clients by MAC address. Airoha HTB/ETS is a hardware candidate and is selected only when the driver accepts the per-MAC classifier in hardware. Unsupported directions or classifiers fall back to CPU/IFB. CPU/IFB temporarily disables hardware flow offloading while active and restores the original firewall settings when stopped. Unconfigured clients bypass shaping. IPv4 and IPv6 share each direction limit. Rates are in kbps; 0 means unlimited.", "按 MAC 地址限制客户端。Airoha HTB/ETS 仅在驱动确认硬件接受按 MAC 分类规则后才算硬件可用。方向或分类器不受支持时回退至 CPU/IFB。硬件流量卸载启用时禁止 CPU/IFB，HQoS 不会修改防火墙卸载设置。未配置客户端不进行整形。IPv4 和 IPv6 共用各方向限速，单位 kbps，0 表示不限速。"),
        ("Hardware backend rejected; CPU/IFB fallback is active. Reason: %s", "硬件后端未通过验证，当前已回退到 CPU/IFB。原因：%s"),
        ("QoS error: %s", "QoS 错误：%s"),
        ("Airoha TC probe: %s", "Airoha TC 探测结果：%s"),
        ("not reported", "未提供")
    )
    for msgid, msgstr in translations:
        if f'msgid "{msgid}"' not in po:
            po += f'\nmsgid "{msgid}"\nmsgstr "{msgstr}"\n'
    po_path.write_text(po, encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--package", type=Path, required=True)
    package = parser.parse_args().package.resolve()

    missing = [rel for rel in REQUIRED_FILES if not (package / rel).is_file()]
    require(not missing, "openwrt-25.12 HQoS source tree is incomplete: " + ", ".join(missing))

    makefile_path = package / "Makefile"
    makefile = strip_private_bsp_guard(makefile_path.read_text(encoding="utf-8"))
    for dependency in CPU_DEPENDENCIES:
        require(dependency in makefile, f"HQoS CPU/IFB dependency is missing: {dependency}")
    require("SCAN_DEPS = $(TOPDIR)/package/kernel/linux/modules/netdevices.mk" in makefile,
            "HQoS upstream SCAN_DEPS base must remain intact")
    require("TARGET_airoha_an7581:kmod-sched-ets" in makefile,
            "Airoha TC backend must depend on the open-source ETS scheduler module")
    require("kmod-airoha-an7581-ppe" not in makefile,
            "HQoS must not depend on the private AN7581 BSP PPE module")
    makefile_path.write_text(makefile, encoding="utf-8")

    # The old Airoha backend speaks a private QWRT/BSP sysfs ABI. Remove it;
    # the new backend uses the standard Linux TC netlink interface.
    (package / "root/usr/lib/lua/hqos/airoha.lua").unlink(missing_ok=True)
    template = Path(__file__).with_name("hqos-airoha-tc.lua")
    require(template.is_file(), f"missing open-source Airoha TC backend template: {template}")
    (package / "root/usr/lib/lua/hqos/airoha_tc.lua").write_text(
        template.read_text(encoding="utf-8"), encoding="utf-8"
    )

    adapt_cpu_backend(package)
    adapt_manager(package)
    adapt_view(package)

    cpu = (package / "root/usr/lib/lua/hqos/cpu.lua").read_text(encoding="utf-8")
    for token in ("function M.ready()", "flow_offloading_hw", "disable_firewall_hw_offload",
                  "restore_firewall_hw_offload", "hardware_flowtable_offload() ~= false", "flower skip_hw", "mirred egress redirect"):
        require(token in cpu, f"CPU/IFB fallback contract missing: {token}")

    airoha_tc = (package / "root/usr/lib/lua/hqos/airoha_tc.lua").read_text(encoding="utf-8")
    for token in ("ethtool -i", "airoha_eth", "htb default 1 offload",
                  "ets bands 8 strict 4", "quanta 1514 1514 1514 1514",
                  "priomap 4 5 6 7 3 2 1 0 4 5 6 7 3 2 1 0",
                  "local ets_handle = 20 + minor", "local channel = minor % 4",
                  "qdma_default_channel_reserved = true", "wrr_quanta = {1514, 1514, 1514, 1514}",
                  "priomap = {4, 5, 6, 7, 3, 2, 1, 0, 4, 5, 6, 7, 3, 2, 1, 0}",
                  "skbedit queue_mapping", "skip_sw", "in_hw",
                  "Airoha TC upload MAC offload is not verified",
                  "Airoha per-MAC hardware shaping is not validated",
                  "classification_verified = false", "tc -s -d filter show", "qdma_channels = 4"):
        require(token in airoha_tc, f"open-source Airoha TC validation contract missing: {token}")
    require("ets_handle % 4 == channel" not in airoha_tc,
            "ETS qdisc handle must not be treated as the QDMA channel selector")
    require("qdisc handle major % 4" not in airoha_tc,
            "obsolete ETS qdisc-handle channel mapping comment remains")
    require("an7581-bsp-ppe.0.auto" not in airoha_tc and "airoha-an7581-ppe" not in airoha_tc,
            "new Airoha TC backend must not reference the private BSP sysfs/module ABI")

    manager = (package / "root/usr/lib/lua/hqos/manager.lua").read_text(encoding="utf-8")
    for token in ("backends['airoha-tc']", "requested_backend=='auto'",
                  "state.fallback_from=attempted_backend", "state.fallback_reason=reason",
                  "backends.cpu"):
        require(token in manager, f"HQoS backend selection/fallback contract missing: {token}")
    require("['airoha-ppe']=require 'hqos.airoha'" not in manager and "hqos.airoha'" not in manager,
            "HQoS manager still registers the private Airoha PPE backend")
    require("if name=='airoha-ppe' then name='auto' end" in manager,
            "legacy private Airoha backend settings must migrate to auto")

    config = (package / "root/etc/config/hqos").read_text(encoding="utf-8")
    require(re.search(r"option enabled ['\"]0['\"]", config) is not None,
            "HQoS must remain disabled by default")
    require(re.search(r"option backend ['\"]auto['\"]", config) is not None,
            "HQoS default backend must remain auto")
    view = (package / "htdocs/luci-static/resources/view/hqos.js").read_text(encoding="utf-8")
    for token in ("airoha-tc", "fallback_reason", "state.airoha_tc.reason", "CPU / IFB"):
        require(token in view, f"HQoS LuCI visible hardware/fallback diagnostics missing: {token}")
    require("airoha-ppe" not in view, "HQoS LuCI must not expose the private Airoha PPE backend")

    print("[OK] HQoS: upstream LuCI/RPC/UCI retained; open-source Airoha HTB/ETS candidate is gated by driver, queue and bidirectional MAC tests; CPU/IFB is blocked while hardware Flow Offload is enabled")
    return 0

if __name__ == "__main__":
    sys.exit(main())
