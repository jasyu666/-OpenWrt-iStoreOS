# srun-autologin

广东海洋大学 **GDOU.NET / 海大校园网** 自动登录插件，适用于 OpenWrt / iStoreOS。纯 Lua + shell 实现，无二进制依赖，带 LuCI 可视化配置。

> 仅用于已授权的校园网账号，请遵守学校网络使用规定。仓库内不含任何真实账号、密码或学号。

## 功能

- **双上行**：有线 WAN / Wi-Fi STA 二选一，支持严格模式，认证请求绑定选中的上行接口
- **切换干净**：切到有线 WAN 时先登出 STA 的校园网会话并禁用 STA，只关 STA 所在射频；管理 AP 和 LAN 不受影响
- **双协议**：标准 SRUN（`get_challenge` + HMAC-MD5 + SRBX1/XXTEA + SHA1 chksum）与 Cisco/Ruckus 表单门户
- **设备数预检查**：登录前查询账号在线设备数，自动放弃连接，不会挤掉已有设备
- **状态诊断**：当前状态直接区分“无可用上行 / 设备已满 / 登录失败 / 门户不可达”，并列出每个账号的设备数
- **多账号**：理论支持多账号，可以多办几个宽带
- **双频切换**：
  - 2.4G 模式 = 2.4G STA + 5G 管理 AP
  - 5G 模式 = 5G STA + 2.4G 管理 AP
  - 管理 AP 始终在 STA 的另一频段，避免同一射频 AP+STA
  - 切换频段前自动登出旧频段会话，释放设备名额
  - 频段下拉切换会自动重载页面并重扫该频段，BSSID 列表不会混入另一频段
- **管理 AP 可配置**：SSID / 密码 / 加密方式 / 隐藏；默认 `我是奶娃` / `password`
  - 即双频切换中定义的AP，原有AP配置将被替代
- **BSSID 指定 + 兜底**：可锁定具体 AP；锁定失效时自动改连同 SSID 的其他 AP（开关可关）
- **DHCP 设备名**：可自定义通告设备名，例如 `APPLE 16`
- **LuCI 页面**：服务/校园网自动登录

## 支持环境

- iStoreOS 24.5 / OpenWrt 19.07 ~ 23.05（opkg）
- 测试真机：JDCloud AX1800 Pro（IPQ6018，aarch64，QWRT）
- 2.4G STA + 5G AP、5G STA + 2.4G AP 均已真机验证
- 2.4G ↔ 5G 双向切换、重启恢复、账号设备数 场景均已验证

## 安装

### 方式 A：iStore 手动安装（iStoreOS）

1. 左侧 **iStore** → 设置/我的 → **手动安装**
2. 选择 `srun-autologin_1.0.20_all.ipk` → 安装
3. 安装后在 **TTYD / SSH** 执行：

```sh
/etc/init.d/srun-autologin enable
/etc/init.d/srun-autologin restart
rm -f /tmp/luci-indexcache
rm -rf /tmp/luci-modulecache
```

### 方式 B：TTYD / SSH

```sh
opkg install --force-reinstall /tmp/srun-autologin_1.0.20_all.ipk
/etc/init.d/srun-autologin enable
/etc/init.d/srun-autologin restart
rm -f /tmp/luci-indexcache
rm -rf /tmp/luci-modulecache
```

### 方式 C：一键脚本

```sh
sh /tmp/install-srun-autologin.sh
```

## 配置

打开 **服务/校园网自动登录**：

- **账号**：添加学号/密码；
  
- **上行选择**：有线 WAN / Wi-Fi STA / 自动
  
- **严格二选一**：默认开；启动时优先选定的上行，若它没有 IP 会先用另一条能用的连上，之后锁定，不来回切换；锁定后短暂掉线会先等最多 60 秒恢复
  
- **SSID**：`GDOU.NET` / `海大校园网`
  
- **频段模式**：2.4G STA + 5G AP / 5G STA + 2.4G AP
  
- **指定 AP（BSSID）**：自动，或从当前频段的扫描列表选择；
  
  - 切换频段下拉会自动重载页面并重扫该频段，列表不会混入另一频段的 BSSID。
- **BSSID 兜底**：默认开；锁定 AP 连续不可用约 20 秒后改连同 SSID 的其他 AP
  
- **管理 AP**：SSID / 密码 / 加密 / 隐藏；默认 `我是奶娃` / `password`，**建议修改密码**
  
- **DHCP 设备名**：例如 `APPLE 16`
  
- 点 **“保存&应用”**（提交 UCI 后才会切换射频并重启插件）
  

页面顶部 **“当前状态”** 会给出状态提示

切换频段后，管理 AP 会移动到 STA 的另一频段，需要重连到新的 `我是奶娃`（或你自定义的 SSID）。

## 构建

```sh
python3 package/build_ipk.py
```

产物默认输出到仓库外的 `../dist/`（不会生成在 `publish/` 内；可用 `SRUN_DIST` 覆盖）：

- `../dist/srun-autologin_1.0.20_all.ipk`

分享包（zip + 一键脚本）由维护者在本地生成，不在本仓库构建。

依赖：`curl`、`openssl-util`、`lua`、`luci-lib-jsonc`、`luci-base`、`iwinfo`。

## 目录结构

```text
package/
  Makefile
  build_ipk.py          # 无 SDK 构建 ipk
  src/
    etc/config/srun-autologin
    etc/init.d/srun-autologin
    usr/lib/srun-autologin/main.lua
    usr/lib/srun-autologin/xtea.lua
    usr/lib/lua/luci/controller/srun_autologin.lua
    usr/lib/lua/luci/model/cbi/srun_autologin.lua
    usr/sbin/srun-autologin
    usr/sbin/srun-sta-apply
    usr/sbin/srun-sta-fallback
    usr/sbin/srun-sta-switch
```

## 协议说明

- 门户发现：HTTP 重定向抓取 `ac_id`，兼容 `index_N.html` / Cisco / SRUN
- SRUN：`/cgi-bin/get_challenge` 获取 token，`/cgi-bin/srun_portal` 提交 HMAC-MD5、SRBX1（XXTEA + 自定义 base64）、SHA1 chksum
- 设备数：`/cgi-bin/rad_user_info` 的 `online_device_total` / `online_device_detail`
- 登出：`/cgi-bin/rad_user_dm` 的 `unbind=1`，签名 `sha1(time+username+ip+"1"+time)`
- Ruckus：`POST /SubscriberPortal/hotspotlogin` 表单

## 免责声明

本项目仅供学习与已授权账号的自动化使用。请遵守学校网络管理规定，不要用于绕过计费、共享账号或其他违规用途。因使用本项目造成的后果由使用者自行承担。

## License

MIT

**EN VERSION**

English translation of the file (commands, paths, identifiers, and the default SSID `我是奶娃` are kept unchanged):

---

srun-autologin  
Guangdong Ocean University GDOU.NET / Haida Campus Network auto-login plugin, suitable for OpenWrt / iStoreOS. Implemented purely in Lua + shell, with no binary dependencies, and includes a LuCI visual configuration interface.

Only for authorized campus network accounts. Please comply with the school’s network usage regulations. The repository contains no real accounts, passwords, or student IDs.

## Features

- Dual uplink: choose either wired WAN or Wi-Fi STA; supports strict mode; authentication requests are bound to the selected uplink interface.
- Clean switching: when switching to wired WAN, first log out of the STA campus network session and disable STA, turning off only the radio where STA resides; the management AP and LAN are unaffected.
- Dual protocol: standard SRUN (`get_challenge + HMAC-MD5 + SRBX1/XXTEA + SHA1 chksum`) and Cisco/Ruckus form portal.
- Device count pre-check: query the account’s online device count before login; automatically abort the connection and avoid kicking out existing devices.
- Status diagnostics: the current status directly distinguishes “no available uplink / devices full / login failed / portal unreachable”, and lists the device count for each account.
- Multi-account: theoretically supports multiple accounts; you can subscribe to several broadband accounts.
- Dual-band switching:
  - 2.4G mode = 2.4G STA + 5G management AP
  - 5G mode = 5G STA + 2.4G management AP
  - The management AP is always on the other band from STA, avoiding AP+STA on the same radio.
  - Before switching bands, automatically log out of the old band session to release the device quota.
  - Switching the band dropdown automatically reloads the page and rescans that band, so the BSSID list will not mix in BSSIDs from the other band.
- Configurable management AP: SSID / password / encryption method / hidden; default `我是奶娃` / `password`.
  - That is, the AP defined in dual-band switching; the original AP configuration will be replaced.
- BSSID specification + fallback: can lock to a specific AP; when the lock fails, automatically switch to another AP with the same SSID (the switch can be turned off).
- DHCP device name: can customize the advertised device name, e.g. `APPLE 16`.
- LuCI page: Services / Campus Network Auto Login.

## Supported Environments

- iStoreOS 24.5 / OpenWrt 19.07 ~ 23.05 (`opkg`)
- Tested real device: JDCloud AX1800 Pro (IPQ6018, aarch64, QWRT)
- 2.4G STA + 5G AP and 5G STA + 2.4G AP have both been verified on real hardware.
- 2.4G ↔ 5G bidirectional switching, reboot recovery, and account device count scenarios have all been verified.

## Installation

### Method A: iStore manual installation (iStoreOS)

- Left sidebar iStore → Settings/My → Manual install
- Select `srun-autologin_1.0.20_all.ipk` → Install
- After installation, run in TTYD / SSH:

```sh
/etc/init.d/srun-autologin enable
/etc/init.d/srun-autologin restart
rm -f /tmp/luci-indexcache
rm -rf /tmp/luci-modulecache
```

### Method B: TTYD / SSH

```sh
opkg install --force-reinstall /tmp/srun-autologin_1.0.20_all.ipk
/etc/init.d/srun-autologin enable
/etc/init.d/srun-autologin restart
rm -f /tmp/luci-indexcache
rm -rf /tmp/luci-modulecache
```

### Method C: One-click script

```sh
sh /tmp/install-srun-autologin.sh
```

## Configuration

Open Services / Campus Network Auto Login:

- Account: add student ID/password;
- Uplink selection: wired WAN / Wi-Fi STA / auto
- Strict either-or: enabled by default; at startup, prioritize the selected uplink. If it has no IP, first connect using the other usable uplink, then lock; it will not switch back and forth. After locking, if it briefly goes offline, wait up to 60 seconds for recovery first.
- SSID: `GDOU.NET` / Haida Campus Network
- Band mode: 2.4G STA + 5G AP / 5G STA + 2.4G AP
- Specify AP (BSSID): automatic, or select from the scan list of the current band;
  - Switching the band dropdown automatically reloads the page and rescans that band. The list will not mix in BSSIDs from the other band.
  - BSSID fallback: enabled by default; after the locked AP is continuously unavailable for about 20 seconds, switch to another AP with the same SSID.
- Management AP: SSID / password / encryption / hidden; default `我是奶娃` / `password`; it is recommended to change the password.
- DHCP device name: e.g. `APPLE 16`
- Click “Save & Apply” (the radio will switch and the plugin will restart only after UCI is committed).
- “Current Status” at the top of the page will provide status hints.
- After switching bands, the management AP will move to the other band from STA. You need to reconnect to the new `我是奶娃` (or your customized SSID).

## Build

```sh
python3 package/build_ipk.py
```

The output is by default written outside the repository to `../dist/` (it will not be generated inside `publish/`; can be overridden with `SRUN_DIST`):

```text
../dist/srun-autologin_1.0.20_all.ipk
```

The share package (zip + one-click script) is generated locally by the maintainer and is not built in this repository.

Dependencies: `curl`, `openssl-util`, `lua`, `luci-lib-jsonc`, `luci-base`, `iwinfo`.

## Directory Structure

```text
package/
  Makefile
  build_ipk.py          # Build ipk without SDK
  src/
    etc/config/srun-autologin
    etc/init.d/srun-autologin
    usr/lib/srun-autologin/main.lua
    usr/lib/srun-autologin/xtea.lua
    usr/lib/lua/luci/controller/srun_autologin.lua
    usr/lib/lua/luci/model/cbi/srun_autologin.lua
    usr/sbin/srun-autologin
    usr/sbin/srun-sta-apply
    usr/sbin/srun-sta-fallback
    usr/sbin/srun-sta-switch
```

## Protocol Notes

- Portal discovery: capture `ac_id` via HTTP redirect; compatible with `index_N.html` / Cisco / SRUN.
- SRUN: `/cgi-bin/get_challenge` obtains a token; `/cgi-bin/srun_portal` submits HMAC-MD5, SRBX1 (XXTEA + custom base64), and SHA1 chksum.
- Device count: `online_device_total` / `online_device_detail` from `/cgi-bin/rad_user_info`.
- Logout: `unbind=1` from `/cgi-bin/rad_user_dm`; signature `sha1(time+username+ip+"1"+time)`.
- Ruckus: POST `/SubscriberPortal/hotspotlogin` form.

## Disclaimer

This project is only for learning and automation use with authorized accounts. Please comply with the school’s network management regulations. Do not use it for bypassing billing, sharing accounts, or other violations. The consequences caused by using this project are borne by the user.

## License

MIT
