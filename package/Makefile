include $(TOPDIR)/rules.mk

PKG_NAME:=srun-autologin
PKG_VERSION:=1.0.20
PKG_RELEASE:=1
PKG_LICENSE:=MIT
PKG_MAINTAINER:=local

include $(INCLUDE_DIR)/package.mk

define Package/srun-autologin
  SECTION:=net
  CATEGORY:=Network
  TITLE:=GDOU campus network auto-login (SRUN + Ruckus)
  DEPENDS:=+curl +openssl-util +lua +luci-lib-jsonc +luci-base +iwinfo
  PKGARCH:=all
endef

define Package/srun-autologin/description
  Auto-login daemon for GDOU.NET. Detects the captive-portal ac_id and mode
  (Ruckus SCG form or standard SRUN), checks per-account online device counts,
  and logs in with the first account that has a free slot.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
endef

define Build/Compile
endef

define Package/srun-autologin/install
	$(INSTALL_DIR) $(1)/etc/config $(1)/etc/init.d
	$(INSTALL_DIR) $(1)/usr/lib/srun-autologin $(1)/usr/sbin
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/controller $(1)/usr/lib/lua/luci/model/cbi
	$(INSTALL_CONF) ./src/etc/config/srun-autologin $(1)/etc/config/srun-autologin
	$(INSTALL_BIN) ./src/etc/init.d/srun-autologin $(1)/etc/init.d/srun-autologin
	$(INSTALL_DATA) ./src/usr/lib/srun-autologin/main.lua $(1)/usr/lib/srun-autologin/main.lua
	$(INSTALL_DATA) ./src/usr/lib/srun-autologin/xtea.lua $(1)/usr/lib/srun-autologin/xtea.lua
	$(INSTALL_DATA) ./src/usr/lib/lua/luci/controller/srun_autologin.lua $(1)/usr/lib/lua/luci/controller/srun_autologin.lua
	$(INSTALL_DATA) ./src/usr/lib/lua/luci/model/cbi/srun_autologin.lua $(1)/usr/lib/lua/luci/model/cbi/srun_autologin.lua
	$(INSTALL_BIN) ./src/usr/sbin/srun-autologin $(1)/usr/sbin/srun-autologin
	$(INSTALL_BIN) ./src/usr/sbin/srun-sta-apply $(1)/usr/sbin/srun-sta-apply
	$(INSTALL_BIN) ./src/usr/sbin/srun-sta-fallback $(1)/usr/sbin/srun-sta-fallback
endef

$(eval $(call BuildPackage,srun-autologin))