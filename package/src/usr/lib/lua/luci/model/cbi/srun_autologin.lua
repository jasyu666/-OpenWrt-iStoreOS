local m, s, o
local sys = require "luci.sys"
local util = require "luci.util"
local jsonc = require "luci.jsonc"
local uci = require "luci.model.uci".cursor()

local SCAN_CACHE = "/tmp/srun-sta-scan.json"

local function scan_radio(radio, band)
	local out = sys.exec("iwinfo " .. radio .. " scan 2>/dev/null")
	local aps, cur = {}, nil
	for line in out:gmatch("[^\n]+") do
		local bssid = line:match("Address: (%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
		if bssid then
			if cur then aps[#aps + 1] = cur end
			cur = { bssid = bssid, band = band }
		elseif cur then
			local essid = line:match('ESSID: "([^"]*)"')
			if essid then cur.ssid = essid end
			local signal = line:match("Signal: (%-?%d+) dBm")
			if signal then cur.signal = tonumber(signal) end
			local channel = line:match("Channel: (%d+)")
			if channel then cur.channel = channel end
			local enc = line:match("Encryption: ([^\n]+)")
			if enc then cur.enc = enc end
		end
	end
	if cur then aps[#aps + 1] = cur end
	local out_aps = {}
	for _, ap in ipairs(aps) do
		if ap.ssid and ap.ssid ~= "" then out_aps[#out_aps + 1] = ap end
	end
	return out_aps
end

local function scan_aps(band)
	local f = io.open(SCAN_CACHE, "r")
	if f then
		local data = f:read("*a")
		f:close()
		local ok, obj = pcall(jsonc.parse, data)
		if ok and obj and obj.ts and obj.band == band and obj.aps and os.time() - obj.ts < 60 then
			return obj.aps
		end
	end
	local radio = (band == "5g") and "wifi0" or "wifi1"
	local aps = scan_radio(radio, band)
	local w = io.open(SCAN_CACHE, "w")
	if w then
		w:write(jsonc.stringify({ ts = os.time(), band = band, aps = aps }))
		w:close()
	end
	return aps
end

m = Map("srun-autologin", translate("校园网自动登录"),
	translate("GDOU.NET 自动认证：有线 WAN / Wi-Fi STA 二选一，登录前检查账号设备数，满员自动跳过。"))

-- 当前状态
s = m:section(SimpleSection)
s.title = translate("当前状态")
o = s:option(DummyValue, "_status", "")
o.rawhtml = true
o.cfgvalue = function()
	local out = sys.exec("srun-autologin status 2>&1")
	return "<pre style=\"white-space:pre-wrap;max-height:280px;overflow:auto;font-size:12px\">" ..
		util.pcdata(out) .. "</pre>"
end

-- 基本设置
s = m:section(NamedSection, "settings", "settings", translate("基本设置"))
s.addremove = false

o = s:option(Flag, "enabled", translate("启用"))
o.default = 1
o.rmempty = false

o = s:option(ListValue, "uplink", translate("上行选择"))
o:value("wan", translate("有线 WAN"))
o:value("wwan", translate("Wi-Fi STA"))
o:value("auto", translate("自动（按 prefer）"))
o.default = "wan"

o = s:option(Value, "wan", translate("有线接口名"))
o.default = "wan"
o.datatype = "string"

o = s:option(Value, "wwan", translate("无线接口名"))
o.default = "wwan"
o.datatype = "string"

o = s:option(ListValue, "prefer", translate("自动模式优先"))
o:value("wan", translate("有线 WAN"))
o:value("wwan", translate("Wi-Fi STA"))
o.default = "wan"

o = s:option(Flag, "strict_uplink", translate("严格二选一（首次连上后锁定）"))
o.default = 1
o.description = translate("开启：启动时优先用选定的上行；如果它没有 IPv4，会先用另一条能用的上行连上，之后锁定该上行——只要它还有 IP 就不切换，避免两条同时认证。锁定后短暂掉线（如 BSSID 兜底重连）会先等最多 60 秒恢复，不会立刻切到另一条。关闭：优先上行恢复后会自动切回。")

o = s:option(Flag, "disable_other", translate("选中后断开另一条上行"))
o.default = 0

o = s:option(Value, "check_interval", translate("在线巡检间隔（秒）"))
o.datatype = "uinteger"
o.default = 60

o = s:option(Value, "max_devices", translate("每账号默认设备上限"))
o.datatype = "uinteger"
o.default = 2

-- 无线上行（STA）
s = m:section(NamedSection, "settings", "settings", translate("无线上行（STA）"))
s.addremove = false

-- 切换频段时用 ?band=... 重载页面，让 BSSID 列表重新扫描新频段，
-- 而不是继续用上一次保存的频段。
local band_query = luci.http.formvalue("band")
if band_query ~= "2.4g" and band_query ~= "5g" then band_query = nil end

o = s:option(ListValue, "sta_ssid", translate("SSID"))
o:value("GDOU.NET", "GDOU.NET")
o:value("海大校园网", "海大校园网")
o.default = "GDOU.NET"

o = s:option(ListValue, "sta_band", translate("频段模式"))
o:value("2.4g", translate("2.4G STA + 5G AP"))
o:value("5g", translate("5G STA + 2.4G AP"))
o.default = "2.4g"
if band_query then
	o.cfgvalue = function(self, section) return band_query end
end

o = s:option(DummyValue, "_sta_band_scan", "")
o.rawhtml = true
o.cfgvalue = function()
	return [[<script>
(function(){
	var el = document.querySelector('select[name="cbid.srun-autologin.settings.sta_band"]');
	if (!el) return;
	el.addEventListener('change', function(){
		var u = new URL(window.location.href);
		u.searchParams.set('band', el.value);
		window.location.href = u.toString();
	});
})();
</script>]]
end

local cur_band = band_query or uci:get("srun-autologin", "settings", "sta_band") or "2.4g"
local aps = scan_aps(cur_band == "5g" and "5g" or "2.4g")
o = s:option(ListValue, "sta_bssid", translate("指定 AP（BSSID）"))
o:value("", translate("自动（同 SSID 任意 AP）"))
for _, ap in ipairs(aps) do
	o:value(ap.band .. "|" .. ap.ssid .. "|" .. ap.bssid,
		string.format("%s | %s | %s | %s dBm", ap.ssid, ap.bssid, ap.band, tostring(ap.signal or "?")))
end
local cur_bssid = uci:get("srun-autologin", "settings", "sta_bssid")
if cur_bssid and cur_bssid ~= "" then
	local found = false
	for _, ap in ipairs(aps) do
		if (ap.band .. "|" .. ap.ssid .. "|" .. ap.bssid) == cur_bssid then
			found = true
			break
		end
	end
	if not found then o:value(cur_bssid, translate("当前值") .. ": " .. cur_bssid) end
end
o.description = translate("列表只扫描当前频段，2.4G 模式不会出现 5G 的 BSSID；选择具体 AP 时以该 AP 的频段/SSID 为准，选“自动”才使用上面的 SSID/频段。选中具体 BSSID 后，兜底开关打开时该 AP 失效会自动改连同 SSID 的其他 AP；关闭则严格锁定。")

o = s:option(Flag, "band_isolation", translate("AP 自动切到 STA 的另一频段"))
o.default = 1
o.description = translate("开启：2.4G 模式 = 2.4G STA + 5G AP；5G 模式 = 5G STA + 2.4G AP。管理 AP 始终在 STA 的另一频段，避免同一射频 AP+STA。切换后手机需要重连到新频段的管理 AP。关闭：AP 保持 5G（只适合 2.4G STA）。")

o = s:option(Flag, "fallback_same_ssid", translate("BSSID 失效时兜底到同 SSID"))
o.default = 1
o.description = translate("锁定 BSSID 连续不可用时，自动删除 BSSID、保留 SSID，改连同 SSID 的其他 AP（同一频段）。关闭则严格锁定该 BSSID。")

o = s:option(Value, "dhcp_hostname", translate("DHCP 设备名"))
o.default = ""
o.placeholder = "APPLE 16"
o.description = translate("发给校园网 DHCP 的 hostname（option 12），例如 APPLE 16；留空则用系统主机名。")

-- 管理 AP（手机连接用）
s = m:section(NamedSection, "settings", "settings", translate("管理 AP（手机连接）"))
s.addremove = false

o = s:option(Value, "ap_ssid", translate("AP SSID"))
o.default = "我是奶娃"
o.rmempty = false
o.datatype = "string"
o.description = translate("手机管理用的 Wi-Fi 名称。AP 始终在 STA 的另一个频段：2.4G STA 时 AP 在 5G，5G STA 时 AP 在 2.4G。")

o = s:option(Value, "ap_key", translate("AP 密码"))
o.default = "password"
o.password = true
o.rmempty = false
o.datatype = "minlength(8)"
o.description = translate("至少 8 位。修改后点“保存&应用”，手机需要用新 SSID/密码重连。")

o = s:option(ListValue, "ap_encryption", translate("AP 加密"))
o:value("psk2", "WPA2-PSK")
o:value("psk", "WPA-PSK")
o:value("none", translate("开放（不推荐）"))
o.default = "psk2"

o = s:option(Flag, "ap_hidden", translate("隐藏 AP"))
o.default = 0
o.description = translate("开启后手机需要手动输入 SSID 才能连接。")

-- 账号列表
s = m:section(TypedSection, "account", translate("账号"))
s.anonymous = true
s.addremove = true
s.template = "cbi/tblsection"

o = s:option(Value, "username", translate("账号"))
o.rmempty = false
o.datatype = "string"

o = s:option(Value, "password", translate("密码"))
o.password = true
o.rmempty = false

o = s:option(Value, "priority", translate("优先级（小优先）"))
o.datatype = "uinteger"
o.default = 100

o = s:option(Value, "max_devices", translate("设备上限"))
o.datatype = "uinteger"
o.default = 2

o = s:option(Flag, "enabled", translate("启用"))
o.default = 0

function m.on_after_commit(self)
	-- 标准“保存&应用”提交 UCI 后再切换射频，避免读取未提交的配置。
	sys.call("nohup sh -c 'srun-sta-apply >/tmp/srun-sta-apply.log 2>&1; /etc/init.d/srun-autologin restart' >/dev/null 2>&1 &")
end

return m