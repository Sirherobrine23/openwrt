include $(TOPDIR)/rules.mk

PKG_NAME:=airoha-xdsl-app
PKG_VERSION:=1.0
PKG_RELEASE:=1

PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk
include $(INCLUDE_DIR)/kernel.mk

define Package/airoha-xdsl-app
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Airoha xDSL control and ubus metrics
  DEPENDS:=@TARGET_airoha +libnl-tiny +libubus +libubox +libblobmsg-json
endef

define Package/airoha-xdsl-app/description
  OpenWrt C daemon (airoha-xdsl-d) using Generic Netlink + ubus + uloop,
  UCI configuration, and hotplug integration for Airoha EN751627 xDSL.
endef

TARGET_CFLAGS += -I$(STAGING_DIR)/usr/include/libnl-tiny -isystem $(LINUX_DIR)/user_headers/include

define Package/airoha-xdsl-app/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/airoha-xdsl-d $(1)/usr/sbin/airoha-xdsl-d

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/dsl_control $(1)/etc/init.d/dsl_control

	$(INSTALL_DIR) $(1)/etc/hotplug.d/dsl
	$(INSTALL_BIN) ./files/etc/hotplug.d/dsl/10_airoha_dsl.sh $(1)/etc/hotplug.d/dsl/10_airoha_dsl.sh

	$(INSTALL_DIR) $(1)/usr/share/rpcd/acl.d
	$(INSTALL_DATA) ./files/usr/share/rpcd/acl.d/airoha-xdsl-app.json $(1)/usr/share/rpcd/acl.d/airoha-xdsl-app.json
endef

$(eval $(call BuildPackage,airoha-xdsl-app))
