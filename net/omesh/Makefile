# SPDX-License-Identifier: GPL-2.0-only
#
# omesh: one batman-adv mesh over 802.11s wireless and Ethernet backhaul.
# The same Makefile builds the .ipk (OpenWrt 24.10 SDK, opkg) and the .apk
# (OpenWrt 25.12 SDK, apk). Arch independent: shell scripts only.

include $(TOPDIR)/rules.mk

PKG_NAME:=omesh
PKG_VERSION:=0.1.0
PKG_RELEASE:=1

PKG_LICENSE:=GPL-2.0-only
PKG_MAINTAINER:=omesh contributors

include $(INCLUDE_DIR)/package.mk

define Package/omesh
	SECTION:=net
	CATEGORY:=Network
	TITLE:=batman-adv mesh over 802.11s and Ethernet backhaul
	DEPENDS:=+kmod-batman-adv +batctl-default
	PKGARCH:=all
endef

define Package/omesh/description
omesh turns a router into a node of one batman-adv mesh whose links are
802.11s wireless mesh interfaces and Ethernet ports (wired backhaul).
bat0 is bridged into the LAN so clients on every node share one network.
It writes the network, wireless and dhcp UCI config with a backup and a
timed rollback. Commands are omesh check, plan, apply, confirm and remove.
Wireless mesh needs a wpad or wpa-supplicant variant with mesh and SAE
support, for example wpad-mesh-mbedtls or wpad-mbedtls, installed in place
of wpad-basic-*. It is not a dependency because the wpad variants conflict.
endef

define Package/omesh/conffiles
/etc/config/omesh
endef

define Build/Prepare
endef

define Build/Configure
endef

define Build/Compile
endef

# Every file under files/ must be covered by one line below (checked by
# tests/cases/80_makefile.sh). Globs keep new lib modules and uci-defaults
# packaged without editing this file. Only these line forms are used, so that
# scripts/mkipk.py can read the same rules:
#   $(INSTALL_DIR) $(1)/dir
#   $(INSTALL_BIN|INSTALL_DATA|INSTALL_CONF) ./files/src... $(1)/dir/
#   $(if $(wildcard ./files/glob),<one of the lines above>)   (optional files)
define Package/omesh/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) ./files/usr/sbin/omesh $(1)/usr/sbin/
	$(INSTALL_DIR) $(1)/usr/lib/omesh
	$(INSTALL_DATA) ./files/usr/lib/omesh/*.sh $(1)/usr/lib/omesh/
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/etc/config/omesh $(1)/etc/config/
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/omesh $(1)/etc/init.d/
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) ./files/lib/upgrade/keep.d/omesh $(1)/lib/upgrade/keep.d/
	$(if $(wildcard ./files/etc/uci-defaults/*),$(INSTALL_DIR) $(1)/etc/uci-defaults)
	$(if $(wildcard ./files/etc/uci-defaults/*),$(INSTALL_BIN) ./files/etc/uci-defaults/* $(1)/etc/uci-defaults/)
endef

# Runs only on a real removal: not in image builds (IPKG_INSTROOT set) and not
# on upgrades (PKG_UPGRADE=1). Order differs per release:
#   24.10 opkg: default_prerm runs this text first (in a subshell), then the
#               init script's stop+disable, which ends the rollback waiter.
#   25.12 apk:  pre-deinstall runs default_prerm (stop+disable) first, then
#               this text inlined: it must never call exit.
# In both cases /usr/sbin/omesh still exists here. The only network change is
# the rollback of an apply/remove that was never confirmed: otherwise its
# pending marker would survive the removal and a later reinstall would start
# the waiter again and restore that (by then old) backup. The waiter and this
# rollback both use `rollback --if-pending TOKEN` under omesh's lock, so a race
# between them restores at most once. Must end with status 0 (24.10 returns
# the status of this text from default_prerm).
define Package/omesh/prerm
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ] && [ "$${PKG_UPGRADE}" != "1" ]; then
	if [ -f /etc/omesh/pending ]; then
		omesh_token="$$(sed -n 's/^token=//p' /etc/omesh/pending | head -n 1)"
		echo "omesh: *** an 'omesh apply' or 'omesh remove' was never confirmed ***"
		echo "omesh: rolling it back before the package is removed (the network restarts)"
		if [ -n "$${omesh_token}" ] && /usr/sbin/omesh rollback --if-pending "$${omesh_token}"; then
			echo "omesh: the unconfirmed change was rolled back"
		else
			echo "omesh: ROLLBACK FAILED. To recover by hand: copy network, wireless and dhcp" >&2
			echo "omesh: from the newest directory in /etc/omesh/backup/ to /etc/config/," >&2
			echo "omesh: delete /etc/omesh/pending, then run /etc/init.d/network restart" >&2
		fi
	fi
	if [ -f /etc/omesh/state ]; then
		echo "omesh: the mesh settings omesh applied stay in /etc/config/{network,wireless,dhcp}."
		echo "omesh: to undo them, run 'omesh remove' before removing the package"
		echo "omesh: (reinstall omesh to get the command back); backups are in /etc/omesh/backup/."
	fi
fi
endef

$(eval $(call BuildPackage,omesh))
