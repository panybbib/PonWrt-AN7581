local sys = require "luci.sys"
local network = require "luci.model.network".init()
local m, s, o

m = Map("pppoe", translate("PPPoE Relay"))
m.description = translate("Opening the PPPoE relay allows devices in the Intranet to create a separate PPPoE connection that can cross NAT.")
s = m:section(TypedSection, "pppoe_relay")
s.addremove = true
s.anonymous = true
s.template = "cbi/tblsection"

o = s:option(Flag, "enabled", translate("Enabled"))
o.default = "1"
o.rmempty = false

-- rp-pppoe-relay's init script calls network_get_physdev() for each value.
-- That helper expects a netifd logical interface (e.g. "wan" or "lan"), not
-- a Linux device name (e.g. "eth0"). Resolve the device name inside netifd.
local function add_networks(option)
	for _, net in ipairs(network:get_networks()) do
		local name = net:name()
		if name and name ~= "loopback" then
			local proto = net:get_i18n()
			local label = name
			if proto and proto ~= "" then
				label = ("%s (%s)" % { name, proto })
			end
			option:value(name, label)
		end
	end
end

local hint = translate("Select a logical network interface, not a physical device name such as eth0.")
o = s:option(ListValue, "server_interface", translate("Server Interface"))
add_networks(o)
o.rmempty = false
o.description = hint

o = s:option(ListValue, "client_interface", translate("Client Interface"))
add_networks(o)
o.rmempty = false
o.description = hint

-- The upstream daemon is a procd service. Its own UCI/interface triggers are
-- registered when it starts, so explicitly enable and restart it after the
-- first configuration save as well as subsequent saves.
m.on_after_commit = function(self)
	sys.call("/etc/init.d/pppoe-relay enable >/dev/null 2>&1")
	sys.call("/etc/init.d/pppoe-relay restart >/dev/null 2>&1")
end

o = s:option(Button, "is_run", translate("Check"))
function o.write(self, section)
	local running = (sys.call("pgrep -x pppoe-relay >/dev/null") == 0)
	o.description = "<script>alert('" .. translate(running and "RUNNING" or "NOT RUNNING") .. "');</script>"
end

return m
