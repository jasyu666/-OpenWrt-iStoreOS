-- Pure Lua 5.1 XXTEA + SRUN custom Base64.
--
-- This iStoreOS Lua build parses hex / large integer literals as int32, so
-- DELTA and TWO32 are written as decimal / computed values on purpose.

local DELTA = 2654435769          -- 0x9E3779B9
local TWO32 = 2 ^ 32

local function bxor(a, b)
  local r, bit = 0, 1
  for _ = 1, 32 do
    local x = a % 2
    local y = b % 2
    if x ~= y then r = r + bit end
    a = (a - x) / 2
    b = (b - y) / 2
    bit = bit * 2
  end
  return r
end

local function lshift(a, n)
  return (a * 2 ^ n) % TWO32
end

local function rshift(a, n)
  return math.floor(a / 2 ^ n) % TWO32
end

local function s(str, with_len)
  local v = {}
  local c = #str
  local i = 1
  while i <= c do
    local b1 = str:byte(i) or 0
    local b2 = str:byte(i + 1) or 0
    local b3 = str:byte(i + 2) or 0
    local b4 = str:byte(i + 3) or 0
    v[#v + 1] = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
    i = i + 4
  end
  if with_len then v[#v + 1] = c end
  return v
end

local function l(v)
  local out = {}
  for i = 1, #v do
    local x = v[i] % TWO32
    out[#out + 1] = string.char(
      x % 256,
      math.floor(x / 256) % 256,
      math.floor(x / 65536) % 256,
      math.floor(x / 16777216) % 256
    )
  end
  return table.concat(out)
end

local function xxtea_encrypt(plain, key)
  local v = s(plain, true)
  local k = s(key, false)
  for i = #k + 1, 4 do k[i] = 0 end
  local n = #v - 1
  if n < 1 then return plain end
  local z = v[n + 1]
  local y = v[1]
  local q = 6 + math.floor(52 / (n + 1))
  local d = 0
  while q > 0 do
    q = q - 1
    d = (d + DELTA) % TWO32
    local e = math.floor(d / 4) % 4
    for p = 0, n - 1 do
      y = v[p + 2]
      local m = bxor(rshift(z, 5), lshift(y, 2))
      m = (m + bxor(bxor(rshift(y, 3), lshift(z, 4)), bxor(d, y))) % TWO32
      m = (m + bxor(k[bxor(p % 4, e) + 1], z)) % TWO32
      z = (v[p + 1] + m) % TWO32
      v[p + 1] = z
    end
    y = v[1]
    local m = bxor(rshift(z, 5), lshift(y, 2))
    m = (m + bxor(bxor(rshift(y, 3), lshift(z, 4)), bxor(d, y))) % TWO32
    m = (m + bxor(k[bxor(n % 4, e) + 1], z)) % TWO32
    z = (v[n + 1] + m) % TWO32
    v[n + 1] = z
  end
  return l(v)
end

local CUSTOM = "LVoJPiCN2R8G90yg+hmFHuacZ1OWMnrsSTXkYpUq/3dlbfKwv6xztjI7DeBE45QA"

local function b64(data)
  local out = {}
  local i = 1
  while i <= #data do
    local a = data:byte(i) or 0
    local b = data:byte(i + 1)
    local c = data:byte(i + 2)
    local n = a * 65536 + (b or 0) * 256 + (c or 0)
    local c1 = math.floor(n / 262144) % 64
    local c2 = math.floor(n / 4096) % 64
    local c3 = b and (math.floor(n / 64) % 64) or 64
    local c4 = c and (n % 64) or 64
    out[#out + 1] = CUSTOM:sub(c1 + 1, c1 + 1)
    out[#out + 1] = CUSTOM:sub(c2 + 1, c2 + 1)
    out[#out + 1] = c3 == 64 and "=" or CUSTOM:sub(c3 + 1, c3 + 1)
    out[#out + 1] = c4 == 64 and "=" or CUSTOM:sub(c4 + 1, c4 + 1)
    i = i + 3
  end
  return table.concat(out)
end

local function srun_info(info_json, token)
  return "{SRBX1}" .. b64(xxtea_encrypt(info_json, token))
end

return {
  xxtea_encrypt = xxtea_encrypt,
  b64 = b64,
  srun_info = srun_info,
}