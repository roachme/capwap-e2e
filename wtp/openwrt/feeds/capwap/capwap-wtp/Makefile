include $(TOPDIR)/rules.mk

PKG_NAME:=capwap-wtp
PKG_VERSION:=0.1.0
PKG_RELEASE:=1

CAPWAP_SRC?=/src/capwap-wtp

include $(INCLUDE_DIR)/package.mk

define Package/capwap-wtp
  SECTION:=net
  CATEGORY:=Network
  TITLE:=CAPWAP WTP daemon (development build)
endef

define Package/capwap-wtp/description
  CAPWAP WTP built from the local capwap-wtp source tree.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	cd $(CAPWAP_SRC) && tar --exclude=build --exclude='*.o' --exclude=.git -cf - . | tar -xf - -C $(PKG_BUILD_DIR)
	rm -f $(PKG_BUILD_DIR)/common/pcap.c
endef

define Build/Compile
	$(MAKE) -C $(PKG_BUILD_DIR) CC="$(TARGET_CC) -DCW_OPENWRT" AR="$(TARGET_AR)"
endef

define Package/capwap-wtp/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/build/wtp $(1)/usr/sbin/wtp
endef

$(eval $(call BuildPackage,capwap-wtp))
