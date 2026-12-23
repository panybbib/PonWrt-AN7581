-- SPDX-License-Identifier: GPL-2.0-only
-- Airoha open-source HTB/ETS candidate backend.
--
-- This backend is deliberately fail-closed:
--   * the running netdev must resolve to the in-tree airoha_eth driver;
--   * HTB qdisc/class creation must be accepted with "offload";
--   * each MAC classifier must be accepted with skip_sw and reported in_hw;
--   * the actual QDMA channel allocation is tested by adding the HTB classes;
--   * runtime status counts a direction as hardware-active only after packets
--     have been observed by its in-hardware filter.
--
-- The current upstream airoha_eth driver only assigns PPE QoS channels by
-- GDM/DSA port. It does not provide a verified routed upload MAC -> HTB queue
-- mapping. Routed WAN egress has the router's source MAC after L3/NAT, not the
-- original LAN client's MAC. Upload policies therefore fail closed and the
-- manager falls back to CPU/IFB in automatic mode.
local fs, json = require 'nixio.fs', require 'luci.jsonc'
local interface = require 'hqos.interface'
local M = { name = 'airoha-tc' }
local state_path = '/var/run/hqos-airoha-tc.json'
local selected_value, selected

local function quote(s)
 return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function output(cmd)
 local p = io.popen(cmd .. ' 2>/dev/null', 'r')
 if not p then return '' end
 local s = p:read('*a') or ''
 p:close()
 return s
end

local function read_json(cmd)
 local value = json.parse(output(cmd))
 return type(value) == 'table' and value or {}
end

local function run(cmd)
 local rc = os.execute(cmd .. ' >/var/run/hqos-airoha-tc.out 2>/var/run/hqos-airoha-tc.error')
 assert(rc == 0, 'Airoha TC: ' .. cmd .. ': ' ..
  (fs.readfile('/var/run/hqos-airoha-tc.error') or 'command failed'))
end

local function driver_of(dev)
 local info = output('ethtool -i ' .. quote(dev))
 return info:match('driver:%s*(%S+)')
end

local function has_airoha_driver(dev, seen)
 seen = seen or {}
 if not dev or seen[dev] then return false end
 seen[dev] = true
 if driver_of(dev) == 'airoha_eth' then return true end
 local iter = fs.dir('/sys/class/net/' .. dev)
 if iter then
  for entry in iter do
   local lower = entry:match('^lower_(.+)$')
   if lower and has_airoha_driver(lower, seen) then return true end
  end
 end
 return false
end

local function netifd_status(name)
 return read_json('ubus call network.interface.' .. quote(name) .. ' status')
end

local function selection()
 if not selected then selected = interface.resolve(selected_value) end
 return selected
end

local function wan_netdev()
 local status = netifd_status('wan')
 return status.device or status.l3_device, status
end

local function hardware_devices()
 local s = selection()
 local result, seen = {}, {}
 local function add(dev)
  if type(dev) == 'string' and dev ~= '' and not seen[dev] then
   seen[dev] = true
   result[#result + 1] = dev
  end
 end
 add(s.root)
 for _, dev in ipairs(s.ports or {}) do add(dev) end
 local wan = wan_netdev()
 add(wan)
 return result
end

function M.configure(cursor, value)
 selected_value = value or cursor:get('hqos', 'global', 'interface') or 'lan'
 selected = nil
end

function M.current_interface()
 return selected_value or 'lan'
end

function M.diagnostics()
 local result = {
  backend = M.name,
  driver_ok = false,
  driver = 'not-detected',
  htb_offload = 'not-tested',
  ets_offload = 'not-tested',
  qdma_engines = 2,
  qdma_channels_per_engine = 4,
  qdma_queues_per_channel = 8,
  qdma_default_channel_reserved = true,
  -- DTS reservations are capacity metadata, not proof of runtime initialization.
  qdma_memory = {
   qdma0 = { role = 'lan', reserved_bytes = 33554432, payload_bytes = 2048, expected_forward_buffers = 16384 },
   qdma1 = { role = 'wan', reserved_bytes = 16777216, payload_bytes = 1024, expected_forward_buffers = 16384 }
  },
  qdma_telemetry = { source = 'not-exported', runtime_initialization = 'unknown', per_ring_counters = 'unavailable' },
  mac_classifier = { schema_version = 1, active = false, source = 'not-implemented', cpu_path = 'not-implemented', ppe_foe_path = 'not-implemented' },
  max_clients = 3,
  ets = {
   bands = 8,
   strict_bands = 4,
   wrr_bands = 4,
   wrr_quanta = {1514, 1514, 1514, 1514},
   priomap = {4, 5, 6, 7, 3, 2, 1, 0, 4, 5, 6, 7, 3, 2, 1, 0}
  },
  upload_mac = {
   supported = false,
   reason = 'HTB is egress shaping; routed/NAT WAN egress no longer carries the LAN client source MAC'
  },
  download_mac = {
   supported = false,
   classification_verified = false,
   traffic_seen = false,
   reason = '当前 Linux 6.18 Airoha PPE 将硬件加速流量按 DSA/GDM 端口分配 QoS channel，尚无可证明的客户端 MAC 到 QDMA 队列映射；按 MAC 硬件整形保持禁用并回退 CPU/IFB'
  }
 }
 if not fs.access('/sbin/tc') then
  result.reason = 'tc-full is not installed'
  return result
 end
 if not fs.access('/usr/sbin/ethtool') and not fs.access('/sbin/ethtool') then
  result.reason = 'ethtool is not installed; cannot identify the active netdev driver'
  return result
 end
 local ok, devices = pcall(hardware_devices)
 if not ok then
  result.reason = tostring(devices)
  return result
 end
 local matched = {}
 for _, dev in ipairs(devices) do
  if has_airoha_driver(dev) then matched[#matched + 1] = dev end
 end
 result.devices = devices
 result.airoha_devices = matched
 result.driver_ok = #matched > 0
 if result.driver_ok then
  result.driver = 'airoha_eth'
  result.reason = '已识别 airoha_eth 驱动；当前驱动的 PPE 流量按端口分配 QoS channel，尚未验证按客户端 MAC 分类到 QDMA 队列，因此不启用 per-MAC 硬件整形'
 else
  result.reason = 'No selected WAN/LAN netdev resolves to the running airoha_eth driver'
 end
 return result
end

function M.probe()
 -- Do not auto-select an unverified per-MAC backend. The current open-source
 -- PPE maps accelerated flows by DSA/GDM port, not by client MAC.
 return nil
end

function M._probe_candidate_disabled()
 local d = M.diagnostics()
 if not d.driver_ok or not fs.access('/sbin/tc') then return nil end
 return {
  backend = M.name,
  max_clients = 3,
  max_rate = 2500000,
  qdma_channels = 4,
  qdma_default_channel_reserved = true
 }
end

function M.ready()
 return M.probe() ~= nil
end

function M.reason()
 return M.diagnostics().reason
end

local function fdb_port(root, mac)
 local entries = read_json('bridge -j fdb show br ' .. quote(root))
 for _, entry in ipairs(entries) do
  if type(entry.mac) == 'string' and entry.mac:lower() == mac:lower() and
     type(entry.dev) == 'string' then
   return entry.dev
  end
 end
 return nil
end

local function root_qdisc(dev)
 for _, q in ipairs(read_json('tc -j qdisc show dev ' .. quote(dev))) do
  if q.root then return q end
 end
 return nil
end

local function current_hardware_state()
 return json.parse(fs.readfile(state_path) or '')
end

function M.snapshot()
 assert(M.ready(), M.reason())
 assert(not current_hardware_state(), 'Airoha TC already owns a runtime configuration')
 local s = selection()
 return { selection = s, backend = M.name }
end

local function delete_owned_qdisc(dev)
 for _, q in ipairs(read_json('tc -j qdisc show dev ' .. quote(dev))) do
  if q.root and q.kind == 'htb' and (q.handle == '7:' or q.handle == '7:0') then
   os.execute('tc qdisc del dev ' .. quote(dev) .. ' root handle 7: >/dev/null 2>&1')
   return
  end
 end
end

function M.restore(snapshot)
 local state = current_hardware_state()
 local dev = (snapshot and snapshot.port) or (state and state.port)
 if dev then delete_owned_qdisc(dev) end
 fs.unlink(state_path)
end

function M.prepare(snapshot)
 return snapshot
end

local function filter_block(text, pref)
 local marker = 'pref ' .. tostring(pref)
 local first = text:find(marker, 1, true)
 if not first then return nil end
 local next_pref = text:find('\npref ', first + #marker, true)
 return text:sub(first, next_pref and next_pref - 1 or #text)
end

local function filter_seen_in_hardware(dev, pref, mac, queue)
 local text = output('tc -s -d filter show dev ' .. quote(dev) .. ' parent 7:')
 local block = filter_block(text, pref)
 if not block then return false end
 if not block:find('in_hw', 1, true) then return false end
 if not block:lower():find(mac:lower(), 1, true) then return false end
 if not block:find('queue_mapping ' .. tostring(queue), 1, true) then return false end
 return true
end

function M.apply(clients, snapshot)
 assert(M.ready(), M.reason())
 local download = {}
 for _, c in ipairs(clients) do
  if (c.upload or 0) > 0 then
   error('Airoha TC upload MAC offload is not verified: HTB is egress-only and routed/NAT WAN egress sees the router MAC. CPU/IFB fallback required', 0)
  end
  if (c.download or 0) > 0 then download[#download + 1] = c end
 end
 if #download == 0 then return end
 assert(#download <= 3, 'Airoha QDMA has four QoS channels; one is reserved for the default class, so at most three per-MAC classes can be allocated')
 local s = snapshot.selection or selection()
 if #download > 0 then
  error('Airoha per-MAC hardware shaping is not validated: PPE QoS channels are assigned by DSA/GDM port, not by a proven client-MAC classifier. CPU/IFB fallback required', 0)
 end
 local port
 for _, c in ipairs(download) do
  local dev = fdb_port(s.root, c.mac)
  assert(dev, 'Airoha TC download test failed: bridge FDB has no learned port for ' .. c.mac)
  if port and port ~= dev then
   error('Airoha TC download test failed: clients span multiple switch ports; current QDMA channel ownership cannot be proven collision-free', 0)
  end
  port = dev
 end
 local dev_driver = driver_of(port)
 assert(dev_driver == 'dsa' or dev_driver == 'airoha_eth',
  'Airoha TC download test failed: client port is not an Airoha DSA/airoha_eth netdev (' .. tostring(dev_driver) .. ')')
 local current = root_qdisc(port)
 if current and current.kind ~= 'mq' and current.kind ~= 'noqueue' then
  error('Airoha TC download test refused to replace existing root qdisc ' .. tostring(current.kind), 0)
 end
 snapshot.port = port
 -- Persist the device before any qdisc mutation so the manager can roll
 -- back even if an intermediate tc command fails.
 assert(fs.writefile(state_path, json.stringify({port = port, clients = download,
  qdma_channels = 4, backend = M.name, preparing = true})),
  'Cannot save Airoha TC rollback state')
 local ok, err = pcall(function()
  -- The in-tree driver allocates one QDMA QoS channel per HTB leaf.
  -- Class minors 1..4 map to channels minor % 4; class 1 is the default.
  run('tc qdisc replace dev ' .. quote(port) .. ' root handle 7: htb default 1 offload')
  local htb = output('tc -d qdisc show dev ' .. quote(port) .. ' root')
  assert(htb:find('htb', 1, true) and htb:find('offload', 1, true),
   'Airoha TC HTB root qdisc is not reported with hardware offload enabled')
  run('tc class add dev ' .. quote(port) .. ' parent 7: classid 7:1 htb rate 2500000kbit ceil 2500000kbit')
  for i, c in ipairs(download) do
   local minor = i + 1
   local channel = minor % 4
   local queue = 32 + channel
   c.down_queue = queue
   run('tc class add dev ' .. quote(port) .. ' parent 7: classid 7:' .. minor ..
    ' htb rate ' .. c.download .. 'kbit ceil ' .. c.download .. 'kbit quantum 1514')
   -- ETS is installed beneath each HTB leaf. Airoha supports eight bands:
   -- four strict-priority bands followed by four WRR bands. The four
   -- quanta values therefore apply only to WRR bands 4..7.
   -- The driver's fixed hardware layout requires this priority map for
   -- priorities 0..7; repeat it for priorities 8..15 rather than relying
   -- on the generic ETS default (all unmapped priorities use the last band).
   --
   -- HTB and ETS select the QDMA channel from the parent HTB class minor.
   -- The Linux 6.18 Airoha ETS callback uses TC_H_MIN(opt->parent) % channels;
   -- the ETS qdisc handle is only a unique Linux identifier, not a channel selector.
   local ets_handle = 20 + minor
   run('tc qdisc add dev ' .. quote(port) .. ' parent 7:' .. minor ..
    ' handle ' .. ets_handle .. ': ets bands 8 strict 4 ' ..
    'quanta 1514 1514 1514 1514 ' ..
    'priomap 4 5 6 7 3 2 1 0 4 5 6 7 3 2 1 0')
   local ets = output('tc -d qdisc show dev ' .. quote(port) .. ' parent 7:' .. minor)
   assert(ets:find('ets', 1, true) and
    (ets:find('offload', 1, true) or ets:find('in_hw', 1, true)),
    'Airoha TC ETS qdisc is not reported as hardware offloaded for class 7:' .. minor)
   local pref = 30000 + minor
   c.down_pref = pref
   run('tc filter replace dev ' .. quote(port) .. ' parent 7: protocol all pref ' .. pref ..
    ' flower dst_mac ' .. c.mac .. ' skip_sw action skbedit queue_mapping ' .. queue)
  end
  for _, c in ipairs(download) do
   assert(filter_seen_in_hardware(port, c.down_pref, c.mac, c.down_queue),
    'Airoha TC download classifier for ' .. c.mac ..
    ' is not reported in_hw with the expected QDMA queue_mapping')
  end
 end)
 if not ok then
  pcall(M.restore, {port = port})
  error(tostring(err), 0)
 end
 local state = {port = port, clients = download, qdma_channels = 4,
  qdma_allocated = #download + 1, htb_offload_verified = true,
  ets_offload_verified = true, backend = M.name}
 assert(fs.writefile(state_path, json.stringify(state)), 'Cannot save Airoha TC runtime state')
end

function M.invalidate()
 M.restore(nil)
end

function M.status()
 local d = M.diagnostics()
 local state = current_hardware_state()
 d.installed = state ~= nil
 if state then
  d.device = state.port
  d.clients = #state.clients
  d.qdma_channels = state.qdma_channels
  d.qdma_allocated = state.qdma_allocated
  local htb = output('tc -d qdisc show dev ' .. quote(state.port) .. ' root')
  d.htb_offload_verified = htb:find('htb', 1, true) ~= nil and htb:find('offload', 1, true) ~= nil
  local ets_ok = true
  for _, c in ipairs(state.clients or {}) do
   local minor = c.down_pref - 30000
   local ets = output('tc -d qdisc show dev ' .. quote(state.port) .. ' parent 7:' .. minor)
   if not (ets:find('ets', 1, true) and (ets:find('offload', 1, true) or ets:find('in_hw', 1, true))) then
    ets_ok = false
   end
  end
  d.ets_offload_verified = ets_ok
  d.qdma_available = d.htb_offload_verified and d.ets_offload_verified and state.qdma_allocated ~= nil
  d.download_mac = { supported = false, classification_verified = false, traffic_seen = false,
   reason = '规则 in_hw 仅表示过滤器已安装到硬件，不证明真实客户端流量命中对应 QDMA 队列；当前按 MAC 硬件分类尚未验证，保持 CPU/IFB 回退' }
  d.download_filters = {}
  local text = output('tc -s -d filter show dev ' .. quote(state.port) .. ' parent 7:')
  for _, c in ipairs(state.clients or {}) do
   local block = filter_block(text, c.down_pref)
   local bytes = block and tonumber(block:match('Sent%s+(%d+)%s+bytes')) or 0
   local in_hw = block and block:find('in_hw', 1, true) ~= nil or false
   d.download_filters[c.mac] = {
    in_hw = in_hw,
    bytes = bytes or 0,
    queue = c.down_queue
   }
   if not in_hw then d.download_mac.supported = false end
   if (bytes or 0) > 0 then d.download_mac.traffic_seen = true end
   d.download_filters[c.mac].classification_verified = false
  end
 end
 return d
end

function M.live_clients(clients)
 local state = current_hardware_state()
 if not state then return {} end
 local text = output('tc -s -d filter show dev ' .. quote(state.port) .. ' parent 7:')
 local result = {}
 for _, c in ipairs(state.clients or {}) do
  local block = filter_block(text, c.down_pref)
  local bytes = block and tonumber(block:match('Sent%s+(%d+)%s+bytes')) or 0
  if block and block:find('in_hw', 1, true) then
   result[c.mac] = {up=0, down=c.down_queue, upload=0, download=c.download}
  end
 end
 return result
end

return M
