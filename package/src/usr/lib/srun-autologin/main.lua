#!/usr/bin/lua
-- srun-autologin: GDOU campus network auto-login daemon.
--
-- Supports two portal modes found on campus:
--   cisco: Ruckus SCG form (plaintext POST to /SubscriberPortal/hotspotlogin)
--   srun : standard SRUN encrypted login (/cgi-bin/get_challenge + srun_portal)
--
-- Safety: the device count is checked before every login. A full account is
-- skipped instead of being attempted, because GDOU's AAA "extrudes" (kicks)
-- an existing session when a full account logs in again.

package.path = "/usr/lib/srun-autologin/?.lua;" .. package.path

local jsonc = require "luci.jsonc"
local uci = require "luci.model.uci".cursor()
local xtea = require "xtea"

local TAG = "srun-autologin"
local TMP = "/tmp/srun-autologin"
local PW = TMP .. "/pw"
local USERF = TMP .. "/user"
local INFOF = TMP .. "/info"
local CHKF = TMP .. "/chk"
local STATEF = TMP .. "/state"

local wan_ip = nil
local wan_dev = nil
local wan_wait_logged = false
local last_uplink = nil
local last_uplink_down_since = nil
local waiting_locked = false
local STRICT_GRACE = 60
local cur_uplink = "none"
local cur_mode = "-"
local cur_ac = "-"
local other_disabled = {}
local online_cache = {}

local function log(level, msg)
  io.stderr:write(string.format("[%s] %s\n", level, tostring(msg)))
end

local function info(msg) log("INFO", msg) end
local function warn(msg) log("WARN", msg) end
local function err(msg) log("ERROR", msg) end

local function get(section, option, default)
  local v = uci:get("srun-autologin", section, option)
  if v == nil or v == "" then return default end
  return v
end

local function get_bool(section, option, default)
  local v = uci:get("srun-autologin", section, option)
  if v == nil then return default end
  return v == "1" or v == "true" or v == "yes" or v == "on"
end

local settings = {
  portal = get("settings", "portal", "10.129.1.1"),
  ruckus_portal = get("settings", "ruckus_portal", "http://10.129.0.1:9997/SubscriberPortal/hotspotlogin"),
  wan = get("settings", "wan", "wan"),
  wwan = get("settings", "wwan", "wwan"),
  uplink = get("settings", "uplink", "wan"),
  prefer = get("settings", "prefer", "wan"),
  strict_uplink = get_bool("settings", "strict_uplink", true),
  disable_other = get_bool("settings", "disable_other", false),
  check_interval = tonumber(get("settings", "check_interval", "60")) or 60,
  retry_interval = tonumber(get("settings", "retry_interval", "20")) or 20,
  login_timeout = tonumber(get("settings", "login_timeout", "15")) or 15,
  max_devices = tonumber(get("settings", "max_devices", "2")) or 2,
  online_cache = tonumber(get("settings", "online_cache", "120")) or 120,
  all_full_policy = get("settings", "all_full_policy", "wait"),
  discover_url = get("settings", "discover_url", "http://www.baidu.com/"),
  discover_url2 = get("settings", "discover_url2", "http://connect.rom.miui.com/generate_204"),
  ac_id = get("settings", "ac_id", ""),
  portal_mode = get("settings", "portal_mode", ""),
  verbose = get_bool("settings", "verbose", false),
}

local accounts = {}
uci:foreach("srun-autologin", "account", function(s)
  if s.username and s.password and s.enabled ~= "0" then
    accounts[#accounts + 1] = {
      username = s.username,
      password = s.password,
      domain = s.domain or "",
      priority = tonumber(s.priority) or 100,
      max_devices = tonumber(s.max_devices) or settings.max_devices,
      state = "pending",
      detail = "",
    }
  end
end)
table.sort(accounts, function(a, b) return a.priority < b.priority end)

-- Snapshot for `srun-autologin status`: lets the UI distinguish "no uplink",
-- "all accounts full", "login rejected" and "online" without parsing logs.
local function state_write(phase, message)
  local msg = tostring(message or ""):gsub("[\r\n]+", " ")
  local lines = {
    "updated=" .. os.time(),
    "uplink=" .. tostring(cur_uplink or "none"),
    "uplink_ip=" .. tostring(wan_ip or "-"),
    "dev=" .. tostring(wan_dev or "-"),
    "phase=" .. tostring(phase),
    "message=" .. msg,
    "portal_mode=" .. tostring(cur_mode or "-"),
    "ac_id=" .. tostring(cur_ac or "-"),
  }
  for _, a in ipairs(accounts) do
    local detail = tostring(a.detail or ""):gsub("[\r\n]+", " ")
    lines[#lines + 1] = table.concat({
      "acct=" .. tostring(a.username),
      tostring(a.count or "?"),
      tostring(a.max_devices or "?"),
      tostring(a.state or "unknown"),
      detail,
    }, "|")
  end
  local tmp = STATEF .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then return end
  f:write(table.concat(lines, "\n") .. "\n")
  f:close()
  os.rename(tmp, STATEF)
  os.execute("chmod 600 " .. STATEF)
end

local function login_user(acct)
  return acct.username .. (acct.domain or "")
end

local function shell_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function exec(cmd)
  local f = io.popen(cmd .. " 2>/dev/null")
  if not f then return "" end
  local out = f:read("*a") or ""
  f:close()
  return out
end

local function ensure_tmp()
  os.execute("mkdir -p " .. TMP .. "; chmod 700 " .. TMP)
end

local function write_file(path, data)
  local f = assert(io.open(path, "wb"))
  f:write(data)
  f:close()
  os.execute("chmod 600 " .. path)
end

local function parse_json(text)
  if not text then return nil end
  local ok, obj = pcall(jsonc.parse, text)
  if ok then return obj end
  return nil
end

local function parse_jsonp(text)
  if not text then return nil end
  local body = text:match("%b{}")
  if not body then return nil end
  return parse_json(body)
end

local function json_escape(s)
  s = tostring(s)
  s = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
  return s
end

local function urlencode(s)
  return (tostring(s):gsub("([^%w%-%._~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function iface_arg()
  if wan_dev and wan_dev ~= "" then
    return "--interface " .. shell_quote(wan_dev)
  end
  return ""
end

local function curl(args, timeout)
  return exec("curl -s --connect-timeout 5 --max-time " .. (timeout or 12) .. " " ..
    iface_arg() .. " " .. args)
end

local function fetch(url, timeout)
  return curl(shell_quote(url), timeout)
end

local function md5_hex(data)
  write_file(PW, data)
  local out = exec("openssl dgst -md5 " .. PW)
  return out:match("=%s*(%x+)")
end

local function hmac_md5_hex(key, data)
  write_file(PW, data)
  local out = exec("openssl dgst -md5 -hmac " .. shell_quote(key) .. " " .. PW)
  return out:match("=%s*(%x+)")
end

local function sha1_hex(data)
  write_file(CHKF, data)
  local out = exec("openssl dgst -sha1 " .. CHKF)
  return out:match("=%s*(%x+)")
end

local function safe_name(name)
  return name and name ~= "" and name:match("^[%w_%-%.]+$") ~= nil
end

local function iface_status(name)
  if not safe_name(name) then return nil end
  local out = exec("ubus call network.interface." .. name .. " status")
  local st = parse_json(out)
  if type(st) ~= "table" then return nil end
  local dev = st.l3_device or st.device
  local ip
  local addrs = st["ipv4-address"]
  if type(addrs) == "table" and addrs[1] and addrs[1].address then
    ip = addrs[1].address
  end
  return { name = name, ip = ip, dev = dev, up = st.up and true or false }
end

-- Select exactly one uplink. With strict_uplink=1 (the default) the plugin
-- never falls back to the other uplink, so a wired WAN and a Wi-Fi STA cannot
-- both be authenticated by accident.
local function choose_uplink()
  waiting_locked = false
  local wan = iface_status(settings.wan)
  local wwan = iface_status(settings.wwan)
  local first, second
  if settings.uplink == "wwan" then
    first, second = wwan, wan
  elseif settings.uplink == "wan" then
    first, second = wan, wwan
  else
    if settings.prefer == "wwan" then
      first, second = wwan, wan
    else
      first, second = wan, wwan
    end
  end

  -- Strict = lock after the first successful choice. While the locked uplink
  -- still has an IPv4, never switch to the other one. Before the first
  -- connection (or after the locked one loses its IP), use whichever uplink
  -- actually has an IP; otherwise a dead preferred uplink blocks startup.
  local function has_ip(u) return u ~= nil and u.ip ~= nil end
  if settings.strict_uplink then
    if last_uplink == "wan" and has_ip(wan) then
      last_uplink_down_since = nil
      return wan, wwan
    end
    if last_uplink == "wwan" and has_ip(wwan) then
      last_uplink_down_since = nil
      return wwan, wan
    end
    if last_uplink then
      local now = os.time()
      if not last_uplink_down_since then last_uplink_down_since = now end
      if now - last_uplink_down_since < STRICT_GRACE then
        -- The locked uplink may be in a BSSID fallback / DHCP renewal; wait
        -- for it to recover instead of immediately switching to the other.
        waiting_locked = true
        return nil, first, second
      end
      last_uplink_down_since = nil
    end
    if has_ip(first) then return first, second end
    if has_ip(second) then return second, first end
    return nil, first, second
  end
  if has_ip(first) then return first, second end
  if has_ip(second) then return second, first end
  return nil, first, second
end

local function rad_user_info()
  local url = "http://" .. settings.portal .. "/cgi-bin/rad_user_info?callback=cb&_=" .. os.time()
  return parse_jsonp(fetch(url, 10))
end

local function is_configured_user(name)
  for _, a in ipairs(accounts) do
    if a.username == name or login_user(a) == name then return true end
  end
  return false
end

-- Follow the captive-portal redirect and decide which login page the current
-- NAS/AC uses. Returns {mode="cisco"|"srun"|"online", ac_id=N}.
local function discover()
  local urls = { settings.discover_url, settings.discover_url2 }
  for _, u in ipairs(urls) do
    if u and u ~= "" then
      local resp = curl("-i " .. shell_quote(u), 8)
      local status = resp:match("^HTTP/%d+%.%d+%s+(%d+)")
      local loc = resp:match("[Ll]ocation:%s*([^\r\n]+)")
      local ac
      if loc then
        ac = loc:match("index_(%d+)") or loc:match("ac_id=(%d+)")
      end
      if not ac then
        ac = resp:match("index_(%d+)%.html") or resp:match("ac_id=(%d+)")
      end
      if ac then
        local page = fetch("http://" .. settings.portal .. "/index_" .. ac .. ".html", 8)
        local target = page:match("url=([^\"']+)")
        if target then
          target = target:gsub("&amp;", "&")
          if target:find("srun_portal_cisco", 1, true) then
            return { mode = "cisco", ac_id = ac }
          elseif target:find("srun_portal_pc", 1, true) then
            return { mode = "srun", ac_id = ac }
          end
        end
        -- Fallback: inspect both candidate pages for their markers.
        local cpage = fetch("http://" .. settings.portal .. "/srun_portal_cisco?ac_id=" .. ac .. "&theme=pro", 8)
        if cpage:find("SubscriberPortal/hotspotlogin", 1, true) then
          return { mode = "cisco", ac_id = ac }
        end
        local ppage = fetch("http://" .. settings.portal .. "/srun_portal_pc?ac_id=" .. ac .. "&theme=pro", 8)
        if ppage:find("login-account", 1, true) or ppage:find("srun_portal_pc", 1, true) then
          return { mode = "srun", ac_id = ac }
        end
        return { mode = "srun", ac_id = ac }
      end
      if status == "200" and not resp:find("srun_portal", 1, true) then
        return { mode = "online" }
      end
    end
  end
  if settings.ac_id ~= "" then
    local mode = settings.portal_mode
    if mode ~= "cisco" and mode ~= "srun" then mode = "srun" end
    return { mode = mode, ac_id = settings.ac_id }
  end
  return nil
end

local function cisco_form(ac_id)
  local page = fetch("http://" .. settings.portal .. "/srun_portal_cisco?ac_id=" .. ac_id .. "&theme=pro", 8)
  local function attr(name)
    local v = page:match('name="' .. name .. '"[^>]-value="([^"]*)"')
    if not v then v = page:match('value="([^"]*)"[^>]-name="' .. name .. '"') end
    return v
  end
  local action = page:match('<form[^>]-action="([^"]+)"')
  if action then action = action:gsub("&amp;", "&") end
  local uip = attr("uip")
  if uip then uip = uip:gsub("^%s+", ""):gsub("%s+$", "") end
  return {
    action = action,
    uip = uip,
    url = attr("url"),
    client_mac = attr("client_mac"),
    proxy = attr("proxy"),
  }
end

local function login_cisco(acct, ac_id)
  local form = cisco_form(ac_id)
  local action = form.action or settings.ruckus_portal
  if not action or not action:match("^https?://") then
    return false, "cisco form action not found"
  end
  write_file(USERF, login_user(acct))
  write_file(PW, acct.password)

  local pre = curl("-X POST --data-urlencode " .. shell_quote("user_name@" .. USERF) ..
    " --data-urlencode " .. shell_quote("password@" .. PW) .. " " ..
    shell_quote("http://" .. settings.portal .. "/v1/precheck_account"), 10)
  local pj = parse_json(pre)
  if not pj or tonumber(pj.code) ~= 0 then
    return false, "precheck failed: " .. tostring(pj and pj.message or pre)
  end

  local args = {
    "-i", "-X", "POST",
    "--data-urlencode", shell_quote("uip=" .. (form.uip or wan_ip)),
    "--data-urlencode", shell_quote("url=" .. (form.url or "https://uas.gdou.net/srun_portal_success")),
    "--data-urlencode", shell_quote("client_mac=" .. (form.client_mac or "")),
    "--data-urlencode", shell_quote("proxy=" .. (form.proxy or "0")),
    "--data-urlencode", shell_quote("username@" .. USERF),
    "--data-urlencode", shell_quote("password@" .. PW),
  }
  local resp = curl(table.concat(args, " ") .. " " .. shell_quote(action), 15)
  return true, resp
end

local function login_srun(acct, ac_id)
  local user = login_user(acct)
  write_file(USERF, user)
  local ch_url = "http://" .. settings.portal .. "/cgi-bin/get_challenge?callback=cb&username=" ..
    urlencode(user) .. "&ip=" .. urlencode(wan_ip) .. "&_=" .. os.time()
  local ch = parse_jsonp(fetch(ch_url, 10))
  if not ch or not ch.challenge then
    return false, "challenge failed"
  end
  local token = ch.challenge
  if not token:match("^%x+$") then
    return false, "bad challenge"
  end
  local ip = ch.client_ip or wan_ip
  local hmd5 = hmac_md5_hex(token, acct.password)
  if not hmd5 then
    return false, "hmd5 failed"
  end
  local info_json = '{"username":"' .. json_escape(user) .. '","password":"' ..
    json_escape(acct.password) .. '","ip":"' .. json_escape(ip) ..
    '","acid":"' .. ac_id .. '","enc_ver":"srun_bx1"}'
  local info_s = xtea.srun_info(info_json, token)
  write_file(INFOF, info_s)
  local chkstr = token .. user .. token .. hmd5 .. token .. ac_id .. token .. ip ..
    token .. "200" .. token .. "1" .. token .. info_s
  local chksum = sha1_hex(chkstr)
  if not chksum then
    return false, "chksum failed"
  end

  local args = {
    "--get",
    "--data-urlencode", "callback=cb",
    "--data-urlencode", "action=login",
    "--data-urlencode", shell_quote("username@" .. USERF),
    "--data-urlencode", shell_quote("password={MD5}" .. hmd5),
    "--data-urlencode", shell_quote("os=Windows NT"),
    "--data-urlencode", shell_quote("name=Windows"),
    "--data-urlencode", "double_stack=0",
    "--data-urlencode", shell_quote("chksum=" .. chksum),
    "--data-urlencode", shell_quote("info@" .. INFOF),
    "--data-urlencode", shell_quote("ac_id=" .. ac_id),
    "--data-urlencode", shell_quote("ip=" .. ip),
    "--data-urlencode", "n=200",
    "--data-urlencode", "type=1",
  }
  local resp = curl(table.concat(args, " ") .. " " ..
    shell_quote("http://" .. settings.portal .. "/cgi-bin/srun_portal"), 15)
  local r = parse_jsonp(resp)
  if r and (r.error == "ok" or r.suc_msg == "ip_already_online_error") then
    return true, resp
  end
  return false, tostring(r and (r.error_msg or r.error or r.ecode) or resp)
end

local function verify(acct, timeout)
  local deadline = os.time() + (timeout or settings.login_timeout)
  while os.time() <= deadline do
    local r = rad_user_info()
    if r and r.error == "ok" then
      local name = r.user_name or ""
      if name == acct.username or name == login_user(acct) or is_configured_user(name) then
        return true, r
      end
    end
    os.execute("sleep 1")
  end
  return false, nil
end

local function online_devices(acct)
  local now = os.time()
  local c = online_cache[acct.username]
  if c and now - c.ts < settings.online_cache then
    return c.count, c.data, c.err
  end
  local md5 = md5_hex(acct.password)
  if not md5 then return nil, nil, "md5 failed" end
  local url = "http://" .. settings.portal .. "/v1/srun_portal_online?user_name=" ..
    urlencode(login_user(acct)) .. "&password=" .. md5 .. "&_=" .. now
  local out = fetch(url, 10)
  local j = parse_json(out)
  local count, data, err
  if j then
    if tonumber(j.code) == 0 and type(j.data) == "table" then
      count = #j.data
      data = j.data
    elseif j.message == "没有在线记录" then
      count = 0
    else
      err = j.message or ("code " .. tostring(j.code))
    end
  else
    err = "bad json"
  end
  online_cache[acct.username] = { ts = now, count = count, data = data, err = err }
  return count, data, err
end

local function try_accounts(mode)
  local unknown = 0
  local attempted = false
  local last_err = nil
  for _, acct in ipairs(accounts) do
    local count, _, qerr = online_devices(acct)
    acct.count = count
    if count == nil then
      unknown = unknown + 1
      acct.state = "unknown"
      acct.detail = tostring(qerr)
      warn("account " .. acct.username .. " device count unknown: " .. tostring(qerr))
    elseif count >= acct.max_devices then
      acct.state = "full"
      acct.detail = ""
      info("account " .. acct.username .. " full (" .. count .. "/" .. acct.max_devices .. "), skip")
    else
      acct.state = "trying"
      acct.detail = ""
      info("trying " .. acct.username .. " (" .. count .. "/" .. acct.max_devices .. ") mode=" .. mode.mode)
      local ok, msg
      if mode.mode == "cisco" then
        ok, msg = login_cisco(acct, mode.ac_id)
      else
        ok, msg = login_srun(acct, mode.ac_id)
      end
      attempted = true
      if ok then
        local vok, vinfo = verify(acct, settings.login_timeout)
        if vok then
          acct.state = "logged_in"
          acct.detail = tostring(vinfo.user_name or acct.username) ..
            " ip=" .. tostring(vinfo.online_ip or wan_ip or "-")
          acct.count = tonumber(vinfo.online_device_total) or acct.count
          info("online as " .. tostring(vinfo.user_name or acct.username) ..
            " ip=" .. tostring(vinfo.online_ip or wan_ip))
          state_write("online", "已登录：" .. tostring(vinfo.user_name or acct.username))
          return true
        end
        acct.state = "verify_failed"
        acct.detail = "登录已发送但校验失败"
        last_err = "登录已发送但校验失败"
        warn("login sent but verify failed for " .. acct.username)
      else
        acct.state = "failed"
        acct.detail = tostring(msg)
        last_err = tostring(msg)
        warn("login failed for " .. acct.username .. ": " .. tostring(msg))
      end
    end
    os.execute("sleep 2")
  end
  if unknown > 0 then
    warn(unknown .. " account(s) with unknown device count; will retry next round")
  end
  local full = 0
  for _, acct in ipairs(accounts) do
    if acct.state == "full" then full = full + 1 end
  end
  if full == #accounts then
    state_write("all_full", "所有账号设备已满")
  elseif attempted then
    state_write("login_failed", "登录失败：" .. tostring(last_err or "未知错误"))
  else
    state_write("count_unknown", "部分账号设备数查询失败，稍后重试")
  end
  return false
end

local function main()
  ensure_tmp()
  if #accounts == 0 then
    err("no enabled accounts configured")
    os.exit(1)
  end
  if settings.uplink ~= "wan" and settings.uplink ~= "wwan" then
    settings.uplink = "auto"
  end
  if settings.disable_other and not settings.strict_uplink then
    warn("disable_other=1 requires strict selection; forcing strict_uplink=1")
    settings.strict_uplink = true
  end
  info("starting portal=" .. settings.portal .. " uplink=" .. settings.uplink ..
    " accounts=" .. #accounts .. " max_devices=" .. settings.max_devices)
  local pref_wwan = settings.uplink == "wwan" or
    (settings.uplink == "auto" and settings.prefer == "wwan")
  if pref_wwan and uci:get("wireless", "sta", "disabled") == "1" then
    info("re-enabling STA for wwan uplink")
    os.execute("/usr/sbin/srun-sta-switch on >/tmp/srun-sta-switch.log 2>&1")
  end
  state_write("starting", "插件已启动，等待上行")

  while true do
    local chosen, other = choose_uplink()
    if not chosen then
      if not wan_wait_logged then
        info("no uplink IPv4 (uplink=" .. settings.uplink .. "), waiting")
        wan_wait_logged = true
      end
      wan_ip, wan_dev = nil, nil
      cur_uplink = "none"
      if waiting_locked then
        state_write("waiting_locked", "锁定的上行暂时断开，等待恢复")
      else
        state_write("waiting_uplink", "没有可用的上行 IPv4")
      end
      os.execute("sleep 10")
    else
      wan_wait_logged = false
      wan_ip, wan_dev = chosen.ip, chosen.dev
      cur_uplink = chosen.name
      if last_uplink ~= chosen.name then
        if chosen.name == "wan" then
          -- Do not leave the STA associated/authenticated when the wired
          -- uplink owns the session; this also logs out its portal session.
          info("switching to wan: logout + disable STA")
          os.execute("/usr/sbin/srun-sta-switch off >/tmp/srun-sta-switch.log 2>&1")
        end
        info("uplink=" .. chosen.name .. " ip=" .. chosen.ip ..
          " dev=" .. tostring(chosen.dev))
        last_uplink = chosen.name
      end
      if settings.disable_other and other and other.name ~= chosen.name then
        if (other.ip or other.up) and not other_disabled[other.name] then
          info("disable_other: ifdown " .. other.name)
          os.execute("ifdown " .. other.name .. " 2>/dev/null")
          other_disabled[other.name] = true
        end
      end
      local r = rad_user_info()
      if r and r.error == "ok" then
        if settings.verbose then
          info("online as " .. tostring(r.user_name) ..
            " total=" .. tostring(r.online_device_total))
        end
        local total = tonumber(r.online_device_total)
        for _, acct in ipairs(accounts) do
          acct.detail = ""
          if acct.username == r.user_name or login_user(acct) == r.user_name then
            acct.state = "online"
            acct.count = total
          else
            acct.state = "standby"
            acct.count = nil
          end
        end
        state_write("online", "已在线：" .. tostring(r.user_name or "?"))
        os.execute("sleep " .. settings.check_interval)
      else
        local mode = discover()
        if mode and mode.mode == "online" then
          for _, acct in ipairs(accounts) do acct.state = "standby"; acct.count = nil; acct.detail = "" end
          state_write("online", "无需认证（网络已放行）")
          os.execute("sleep " .. settings.check_interval)
        elseif mode then
          cur_mode = tostring(mode.mode)
          cur_ac = tostring(mode.ac_id or "-")
          info("portal mode=" .. mode.mode .. " ac_id=" .. tostring(mode.ac_id))
          state_write("logging_in", "检测到门户：" .. mode.mode .. " ac_id=" .. tostring(mode.ac_id or "-"))
          if try_accounts(mode) then
            os.execute("sleep " .. settings.check_interval)
          else
            info("no account could log in; retry in " .. settings.retry_interval .. "s")
            os.execute("sleep " .. settings.retry_interval)
          end
        else
          warn("portal discovery failed; retry in " .. settings.retry_interval .. "s")
          state_write("discovery_failed", "无法访问认证门户（上行可能没有真正连通）")
          os.execute("sleep " .. settings.retry_interval)
        end
      end
    end
  end
end

main()