<!-- Research notes gathered 2026-12-13 by reading OpenWrt / routing / apk-tools sources. Each fact is tagged VERIFIED (read in the cited source) or UNVERIFIED. -->

# Fact sheet: batman-adv + 802.11s + Ethernet mesh package for OpenWrt 24.10 / 25.12

Checked 2026-12-13. Branches: `openwrt-24.10` and `openwrt-25.12` exist in openwrt/openwrt, openwrt/routing and openwrt/packages (`git ls-remote`).
Tags: **VERIFIED** = read in the primary source cited. **UNVERIFIED** = not confirmed; what I recalled is stated.
Abbreviations: `R24` = https://raw.githubusercontent.com/openwrt/routing/openwrt-24.10/ , `R25` = .../routing/openwrt-25.12/ ,
`O24` = https://raw.githubusercontent.com/openwrt/openwrt/openwrt-24.10/ , `O25` = .../openwrt/openwrt-25.12/

Current releases (from https://downloads.openwrt.org/.versions.json): stable **25.12.6**, oldstable **24.10.8**. VERIFIED

---------------------------------------------------------------------------------------------------
## 1. batman-adv netifd protocols (routing feed)

Files (same paths on both branches): `batman-adv/files/lib/netifd/proto/{batadv.sh,batadv_hardif.sh,batadv_vlan.sh}`,
plus `batman-adv/files/etc/uci-defaults/99-migrate-batadv_hardif`. VERIFIED (R24, R25)
NOTE: on routing `master` batman-adv/batctl/alfred/mesh11sd are gone; they moved to openwrt/packages `master` (`net/batman-adv` ...).
In 24.10/25.12 they are still in the routing feed. VERIFIED (GitHub tree API of both repos, master + release branches)

### 1a. `proto 'batadv'` (the mesh interface, e.g. bat0) — VERIFIED R25 `batman-adv/files/lib/netifd/proto/batadv.sh`
```
proto_batadv_init_config() {
	no_device=1
	available=1
	proto_config_add_boolean 'aggregated_ogms:bool'
	proto_config_add_boolean 'ap_isolation:bool'
	proto_config_add_boolean 'bonding:bool'
	proto_config_add_boolean 'bridge_loop_avoidance:bool'
	proto_config_add_boolean 'distributed_arp_table:bool'
	proto_config_add_boolean 'fragmentation:bool'
	proto_config_add_string 'gw_bandwidth'
	proto_config_add_string 'gw_mode'
	proto_config_add_int 'gw_sel_class'
	proto_config_add_int 'hop_penalty'
	proto_config_add_string 'isolation_mark'
	proto_config_add_string 'log_level'
	proto_config_add_int 'multicast_fanout'
	proto_config_add_boolean 'multicast_mode:bool'
	proto_config_add_int 'orig_interval'
	proto_config_add_string 'routing_algo'
}
```
- 24.10 has exactly the same list **plus** `proto_config_add_boolean 'network_coding:bool'` (removed in 25.12, together with
  CONFIG_BATMAN_ADV_NC). VERIFIED (diff R24 vs R25)
- The netdev name is the UCI section name: `local iface="$config"` then `batctl meshif "$iface" interface create`. VERIFIED
- `set_default routing_algo 'BATMAN_IV'`; `batctl routing_algo "$routing_algo"` is run before creating the meshif. VERIFIED
- gw_mode: `server` (+ optional gw_bandwidth), `client` (+ optional gw_sel_class), anything else -> `batctl ... gw_mode "off"`. VERIFIED
- option -> batctl mapping: aggregated_ogms->`aggregation`, log_level->`loglevel`, others same name. VERIFIED
- NOT accepted by batadv: `elp_interval`, `throughput_override`, `master` (those are hardif). VERIFIED

### 1b. `proto 'batadv_hardif'` (a lower interface: wifi mesh or Ethernet port) — VERIFIED R25 = R24 (files identical)
```
proto_batadv_hardif_init_config() {
	proto_config_add_int 'elp_interval'
	proto_config_add_int 'hop_penalty'
	proto_config_add_string "master"
	proto_config_add_string 'throughput_override'
}
...
	( proto_add_host_dependency "$config" '' "$master" )
	batctl meshif "$master" interface -M add "$iface"
	[ -n "$elp_interval" ] && batctl hardif "$iface" elp_interval "$elp_interval"
	[ -n "$hop_penalty" ] && batctl hardif "$iface" hop_penalty "$hop_penalty"
	[ -n "$throughput_override" ] && batctl hardif "$iface" throughput_override "$throughput_override"
```
- `master` = name of the batadv interface section (= bat netdev name). VERIFIED
- No `no_device`, so the lower device comes from the normal netifd interface option **`option device '<netdev>'`**
  (netifd: `cur = tb[IFACE_ATTR_DEVICE]; if (!cur) cur = tb[IFACE_ATTR_IFNAME];` -> `ifname` is legacy fallback only).
  VERIFIED netifd interface.c at the pinned commits (24.10: 7901e66c, 25.12: cbb83a18; git.openwrt.org/project/netifd.git)
- Wireless: the wifi-iface's `option network '<hardif section>'` attaches the wifi netdev to that interface
  (netifd `interface_handle_link()` -> `interface_add_link()` sets it as main device when the interface is not a bridge).
  Leave `option device` out of the hardif section for wifi. VERIFIED (netifd interface.c; openwrt.org batman page example:
  `config wifi-iface 'mesh0' ... option network 'nwi_mesh0'` + `config interface 'nwi_mesh0' / option mtu '2304' / option proto 'batadv_hardif' / option master 'bat0'`)
- 1c `batadv_vlan`: only `ap_isolation:bool`. VERIFIED

### 1d. MTU
- The hardif proto has **no** mtu handling. MTU is a netifd device option: `option mtu` in a `config device` section
  (`[DEV_ATTR_MTU] = { .name = "mtu", ...}`, applied if >= 68), **or** directly in the interface section: netifd
  `config_parse_interface()` does `if (!bridge && uci_to_blob(&b, s, simple_device_type.config_params)) iface->device_config = true;`
  so `option mtu '1532'` in the batadv_hardif interface section is applied to its device, including a wifi device linked via
  `network` (`interface_handle_link` -> `interface_set_device_config`). VERIFIED (netifd config.c/device.c/interface.c, both pinned commits)
- Recommendations: open-mesh Quick-start-guide: "increasing the maximum size of a packet over the plain interfaces to
  **1532**, so that packets with the standard MTU of 1500 can pass normaly through bat0" (`ip link set up mtu 1532 dev wlan0`).
  VERIFIED https://www.open-mesh.org/projects/batman-adv/wiki/Quick-start-guide
- openwrt.org batman page (last modified 2026/08/04, read via web.archive.org snapshot 20260811022258 because openwrt.org
  serves an Anubis bot wall): example uses `option mtu '2304'` on the 802.11s hardif, "A minimum of 1532 is suggested ...
  The MTU cannot exceed the link's native MTU"; warns "Do not also set the MTU of bridge 'br-lan' to 2304"; Ethernet links at
  1500 "will reduce the PMTU ... batman-adv is typically configured to manage fragmentation". VERIFIED (archive copy)
- **1536**: not found in any source read. UNVERIFIED (recalled as a common community value). Use 1532 as the documented minimum.
- The same page's example wifi-iface uses `mesh_fwding '0'` and warns: "Do not configure a full 802.11s backhaul using uci, iw or
  packages like mesh11sd as the resulting HWMP mac routing is incompatible with batman-adv." VERIFIED (archive copy)

### 1e. Packages
- `kmod-batman-adv`: 24.10 = 2024.3-r13, 25.12 = 2025.4-r8.
  `DEPENDS:=+BATMAN_ADV_BLA:kmod-lib-crc16 +kmod-lib-crc32c +kmod-cfg80211 +batctl` (same on both). VERIFIED R24/R25 batman-adv/Makefile
  Note: depends on kmod-cfg80211 even for wired-only use.
- batctl: three variants `batctl-tiny`, `batctl-default`, `batctl-full` (24.10 2024.3-r5, 25.12 2025.4-r4); each `PROVIDES:=batctl`;
  binaries go to `/usr/libexec/batctl-<variant>`; `/usr/sbin/batctl` comes from ALTERNATIVES with priority full 300 > default 200 > tiny 100:
  `ALTERNATIVES:=200:/usr/sbin/batctl:/usr/libexec/batctl-default`. VERIFIED R24/R25 batctl/Makefile
  - tiny = settings only (`interface`, `routing_algo`, `gw_mode`, ...; no `originators`, `neighbors`, `ping`, json tables);
    default = settings + tables + json + tools; full = default + `bisect_iv`. VERIFIED
  - The batadv protos call `batctl` for everything, so some batctl must be installed (tiny is enough for the protos). VERIFIED
  - Which provider opkg/apk picks when only `batctl` (virtual) is requested: UNVERIFIED -> depend on `batctl-default` explicitly.
- Kconfig symbols (Config.in): `BATMAN_ADV_BATMAN_V` (default y), `BATMAN_ADV_BLA` (default y), `BATMAN_ADV_DAT` (default y),
  `BATMAN_ADV_MCAST` (default y), `BATMAN_ADV_DEBUG` (n), `BATMAN_ADV_TRACING` (n); 24.10 also `BATMAN_ADV_NC` (default n).
  VERIFIED R24/R25 batman-adv/Config.in. That official buildbot packages use these defaults: UNVERIFIED (expected).
- LuCI protocol support exists: openwrt/luci `protocols/luci-proto-batman-adv`. VERIFIED (luci master tree)

---------------------------------------------------------------------------------------------------
## 2. 802.11s wireless (wifi-scripts)

Implementation differs per release. VERIFIED
- 24.10: shell scripts `package/network/config/wifi-scripts/files/lib/netifd/wireless/mac80211.sh` + `files/lib/netifd/hostapd.sh`. No JSON schema.
- 25.12: Config.in `config WIFI_SCRIPTS_UCODE ... default y`; Makefile copies `files-ucode/*` over `files/*`, so the ucode
  `files-ucode/lib/netifd/wireless/mac80211.sh` + `/usr/share/schema/wireless.wifi-iface.json` / `wireless.wifi-device.json` are used.

### 2a. Option names (25.12 schema wireless.wifi-iface.json, verbatim types) — VERIFIED O25
```
mode {"type": "string"}                     mesh_id {"type": "string"}
encryption {"type": "string"}               key {"description": "Encryption key", "type": "string"}
mesh_fwding {"description": "Enable 802.11s layer-2 routing and forwarding", "type": "boolean"}
mesh_rssi_threshold {"type": "number"}      mesh_gate_announcements {"type": "number"}
mesh_hwmp_rootmode {"type": "number"}       mcast_rate {"description": "Allowed multicast rate", "type": "number"}
network {"type": "array", "items": {"type": "string"}}   ifname {"... Maximum length: 15 characters", "type": "string"}
```
No schema defaults/enums for these (kernel defaults apply when unset). Other mesh keys accepted: mesh_auto_open_plinks,
mesh_awake_window, mesh_confirm_timeout, mesh_element_ttl, mesh_nolearn, mesh_holding_timeout, mesh_hwmp_* (several),
mesh_max_peer_links, mesh_max_retries, mesh_min_discovery_timeout, mesh_path_refresh_time, mesh_plink_timeout,
mesh_power_mode, mesh_retry_timeout, mesh_sync_offset_max_neighor (sic), mesh_ttl.
- `beacon_int` is a **wifi-device** option, not wifi-iface: 25.12 device schema `"default": 100, "minimum": 15, "maximum": 65535`;
  24.10 `config_add_int radio beacon_int chanbw frag rts` with default `beacon_int:100`. VERIFIED
- `mcast_rate` unit is kbit/s (scripts divide by 1000: `rate = int(rate / 1000)` / `$(($2 / 1000))`), e.g. 24000 = 24 Mbit/s. VERIFIED
- 24.10 declares the same mesh names: `config_add_string mesh_id`, `MP_CONFIG_INT="... mesh_hwmp_rootmode ... mesh_gate_announcements ... mesh_rssi_threshold ..."`,
  `MP_CONFIG_BOOL="mesh_auto_open_plinks mesh_fwding mesh_nolearn"`, `MP_CONFIG_STRING="mesh_power_mode"`, `config_add_int mcast_rate`. VERIFIED O24
- `mode 'mesh'` is the value. Encryption: any value other than `none`/empty turns into SAE for mesh:
  25.12 `if (config.encryption && config.encryption != 'none') config.key_mgmt = 'SAE';` and `config.sae_password = "${config.key}"`;
  24.10 `[ "$encryption" = "none" -o -z "$encryption" ] || append wpa_key_mgmt "SAE"` and `sae_password="${key}"`.
  So use `encryption 'sae'` + `key`, or `encryption 'none'`. VERIFIED (O25 supplicant.uc, O24 hostapd.sh)
- 25.12 mesh sets `config.ieee80211w = null` (no PMF setting for mesh). VERIFIED

### 2b. Channel must be fixed — VERIFIED (source logic)
- 25.12: `if (config.channel == "auto") config.channel = 0;` and `get_channel_frequency()` returns `null` for channel < 1,
  so `set_fixed_freq()` (`if (!data.frequency) return;`) adds no frequency. 24.10: freq is only computed when `auto_channel` is 0.
- wpa_supplicant (OpenWrt hostapd pin ca266cc2 for 25.12) `wpa_supplicant_join_mesh()`: `if (!ssid || ... || !ssid->frequency ...) { ret = -ENOENT;`
  and the caller only fills the frequency from a scanned existing mesh BSS (`if (bss) ssid->frequency = bss->freq;`), else "Could not join mesh".
  => without a fixed channel a node cannot start a mesh on its own. Set `channel` to a number (same on all nodes; also same `htmode`/band).
  Source: https://w1.fi/cgit/hostap/plain/wpa_supplicant/mesh.c?id=ca266cc24d8705eb1a2a0857ad326e48b1408b20 and wpa_supplicant.c (same id).
- openwrt.org 802.11s page: "Every device you want to participate in the mesh must be configured in the same way ie same mesh_id,
  same channel, same key." VERIFIED (archive snapshot 20260520083802; page last modified 2025/07/18)

### 2c. Which wpad supports mesh + SAE — VERIFIED O24/O25 package/network/services/hostapd/Makefile (identical logic)
CONFIG_MESH=y is only added for SSL variants `openssl|wolfssl|mbedtls` with LOCAL_VARIANT `mesh` or `full`; the
`files/wpa_supplicant-*.config` files all have `#CONFIG_MESH=y` commented out.
- Mesh+SAE capable (both 24.10 and 25.12): `wpad-openssl`, `wpad-wolfssl`, `wpad-mbedtls` (full),
  `wpad-mesh-openssl`, `wpad-mesh-wolfssl`, `wpad-mesh-mbedtls`, and supplicant-only `wpa-supplicant-openssl`,
  `wpa-supplicant-wolfssl`, `wpa-supplicant-mbedtls`, `wpa-supplicant-mesh-openssl|-wolfssl|-mbedtls`.
- NOT mesh-capable: `wpad-basic`, `wpad-basic-openssl|-wolfssl|-mbedtls` (SAE yes, mesh no), `wpad-mini`, plain `wpad`
  (internal TLS: no CONFIG_SAE, no CONFIG_MESH), `wpa-supplicant` (internal), `-basic`, `-mini`, `-p2p`.
- wpad-mesh-* also `PROVIDES+=wpa-supplicant-mesh wpad-mesh`. VERIFIED
- wpad installs `/usr/sbin/wpad` with symlinks `/usr/sbin/hostapd` and `/usr/sbin/wpa_supplicant`
  (`$(LN) wpad $(1)/usr/sbin/wpa_supplicant`). VERIFIED
- Default wpad in images is per-device; filogic.mk references `wpad-basic-mbedtls`. Generic claim "images ship wpad-basic-mbedtls": UNVERIFIED.

### 2d. Runtime feature detection — VERIFIED O24/O25 hostapd `patches/220-indicate-features.patch` + `src/src/utils/build_features.h`
```
-			   "b:Bc:C:D:de:f:g:G:hi:I:KLMm:No:O:p:P:qsTtuvW");
+			   "b:Bc:C:D:de:f:g:G:hi:I:KLMm:No:O:p:P:qsTtuv::W");
 		case 'v':
+			if (optarg) {
+				exitcode = !has_feature(optarg);
```
- `wpa_supplicant -vmesh` / `-vsae` (argument glued to -v, optional getopt arg) -> exit **0 if supported, 1 if not**, prints nothing.
  Same for `hostapd -v<feat>` (`exit(!has_feature(optarg))`). Plain `-v` prints the version.
- Feature words: eap, 11ac, 11ax, 11be, 11r, acs, sae, owe, suiteb192, wep, hs20, wps, fils, ocv, mesh.
- OpenWrt itself uses exactly this: 25.12 `fs.access('/usr/sbin/wpa_supplicant', 'x') && !system("/usr/sbin/wpa_supplicant -vmesh")`;
  24.10 `if [ -x /usr/sbin/wpa_supplicant ] && wpa_supplicant -vmesh; then`.
- SURPRISE / security: if that check fails, both releases fall back to an `iw`-based mesh (24.10 `mac80211_setup_mesh`,
  25.12 "fallback to wdev setup") that carries no key -> the mesh comes up **unencrypted, silently**, even with encryption 'sae'.
  The tool must check `-vmesh` and `-vsae` itself before writing an encrypted mesh. VERIFIED (code read; no warning emitted)

### 2e. PHY mesh support
- iw prints `\tSupported interface modes:` then one line per mode `\t\t * <mode>`; the mode string is `"mesh point"`
  (iw util.c iftype table). VERIFIED https://git.kernel.org/pub/scm/linux/kernel/git/jberg/iw.git/plain/{util.c,info.c} (master).
  "mesh point" also appears later under "software interface modes"/"valid interface combinations", so parse only the block after
  "Supported interface modes:" up to the first line not starting with `\t\t * `.
- `iw` is always present with wifi: `KernelPackage/cfg80211 ... DEPENDS+= +iw ...` (O24/O25 package/kernel/mac80211/Makefile). VERIFIED
  (iw 6.9 on 24.10, 6.17 on 25.12.)
- openwrt.org 802.11s page uses `iw list | grep "Supported interface modes" -A 9` and lists the mesh wpad variants (same list as 2c). VERIFIED (archive)

---------------------------------------------------------------------------------------------------
## 3. DSA network config

- Bridge format generated by `package/base-files/files/bin/config_generate` (O24 = O25):
```
		add network device
		set network.@device[-1].name='br-$1'
		set network.@device[-1].type='bridge'
	...
	for port in $ports; do uci add_list network.@device[-1].ports="$port"; done
```
  i.e. an **anonymous** `config device` with `option name 'br-lan'`, `option type 'bridge'`, `list ports 'lan1'` ...; the
  interface uses `option device 'br-lan'`. VERIFIED
  -> Find the section by `name`, not by `@device[0]`; remove a port with `uci del_list network.<sec>.ports='lan4'`. (`uci del_list` syntax itself not re-checked in uci source: UNVERIFIED, but it is the counterpart of the `add_list` used above)
- If the board uses bridge VLAN filtering, config_generate also writes `config bridge-vlan` sections (`generate_bridge_vlan`,
  `option ports`) and the interface device becomes `br-lan.<vid>`; a removed port must also be removed from those. VERIFIED (code path)
- A removed DSA user port (e.g. `lan4`) is a normal netdev: `config interface 'mesh_lan4' / option proto 'batadv_hardif' / option master 'bat0' / option device 'lan4'`. VERIFIED (netifd semantics, 1b)
- Gotcha (MTU): DSA user port `max_mtu` comes only from the switch driver: `if (ds->ops->port_max_mtu) user_dev->max_mtu = ds->ops->port_max_mtu(...)`
  and the port is initialised to `ETH_DATA_LEN` (1500). Drivers without `port_max_mtu` cannot go above 1500 -> batman-adv fragments.
  Check `ip -d link show lan4` (`maxmtu`) before setting 1532. VERIFIED Linux v6.6 net/dsa/slave.c, v6.12 net/dsa/user.c
  (kernels: 24.10 x86 `KERNEL_PATCHVER:=6.6`, 25.12 `6.12`).
- Other DSA gotchas (conduit/CPU port must be up; netifd brings it up automatically): UNVERIFIED (recalled).

---------------------------------------------------------------------------------------------------
## 4. Packaging (one Makefile for both SDKs)

- VERSION = `$(PKG_VERSION)-r$(PKG_RELEASE)` (or just PKG_VERSION if no release) — same in 24.10 and 25.12 include/package-defaults.mk. VERIFIED
- apk (25.12) builds with `apk mkpkg --info "version:$(VERSION)"`; apk-tools (OpenWrt pins 3.0.5, commit b5a31c0d) rejects bad
  versions: `version_fromstring(): if (!apk_version_validate(val)) return ADB_ERROR(APKE_PKGVERSION_FORMAT);`.
  Grammar: `/* Alpine version: digit{.digit}...{letter}{_suf{#}}...{~hash}{-r#} */`, suffixes alpha|beta|pre|rc|cvs|svn|git|hg|p.
  => PKG_VERSION `0.1.0` OK; PKG_RELEASE must be an integer (it becomes `-r<N>`); no `-`, no free text like `0.1.0-beta`
  (use `0.1.0_beta1`). VERIFIED (O25 include/package-pack.mk; gitlab.alpinelinux.org/alpine/apk-tools src/version.c, src/apk_adb.c @ b5a31c0d)
  OpenWrt's make files themselves do no extra version check (only apk does). VERIFIED
- Output names: ipk `$(1)_$(VERSION)_$(PKGARCH).ipk` (e.g. `x_0.1.0-r1_all.ipk`); apk `$(1)-$(VERSION).apk`. VERIFIED O25 package-pack.mk
- `PKGARCH:=all` -> ipk `Architecture: all`; apk `$(if $(findstring all,$(PKGARCH)),--info "arch:noarch",...)`. VERIFIED
- conffiles: 24.10 -> `CONTROL/conffiles` (opkg). 25.12 -> written to `/lib/apk/packages/<pkg>.conffiles` plus
  `<pkg>.conffiles_static` (path + sha256); sysupgrade reads `*.conffiles_static` to keep files. apk itself protects `/etc`
  by default (`"+etc"`, `"@etc/init.d"`, `"!etc/apk"`) and writes the package copy as `.apk-new` when the on-disk file was changed.
  VERIFIED (O25 package-pack.mk, O25 sbin/sysupgrade `list_conffiles`, apk-tools database.c)
- Scripts: `Package/<p>/preinst|postinst|prerm|postrm` defines work on both. 24.10: generated CONTROL/postinst calls
  `default_postinst $0 $@`, and your postinst is stored as `postinst-pkg` and run by `default_postinst` in a subshell
  (`( . ".../${pkgname}.postinst-pkg" )`). 25.12: generated `post-install` = shebang + `[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0`
  + `export root=...` `export pkgname=...` + `add_group_and_user` + `default_postinst` + **your postinst text inlined** (shebang removed);
  `post-upgrade` = same with `export PKG_UPGRADE=1`; `pre-deinstall` = `default_prerm` + your prerm inlined. VERIFIED O24/O25 package-pack.mk
  Consequence: on 25.12 an `exit` in your postinst ends the whole script (it runs last, so OK); keep postinst idempotent.
- IPKG_INSTROOT idiom in current packages (Makefile, `$$` escaped): VERIFIED O25 uhttpd/Makefile and rpcd/Makefile
```
define Package/uhttpd-mod-ubus/postinst
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ]; then
	/etc/init.d/uhttpd reload
fi
endef
```
- `default_postinst` (base-files lib/functions.sh, O24 and O25): on a live system (`IPKG_INSTROOT` empty) runs every file of the
  package under `/etc/uci-defaults/` (`( [ -f "$i" ] && cd "$(dirname $i)" && . "$i" ) && rm -f "$i"` then `uci commit`),
  and for every `/etc/init.d/*` file runs `enable` (unless PKG_UPGRADE=1) and `start`. Image builds (IPKG_INSTROOT set) only
  `enable`; uci-defaults then run at first boot. `default_prerm` runs `disable`+`stop`. VERIFIED
  => do not put "configure the mesh now" logic in uci-defaults unless it must run at install time.
- SDK files (x86/64 example): VERIFIED by directory listing
  - https://downloads.openwrt.org/releases/24.10.8/targets/x86/64/openwrt-sdk-24.10.8-x86-64_gcc-13.3.0_musl.Linux-x86_64.tar.zst
  - https://downloads.openwrt.org/releases/25.12.6/targets/x86/64/openwrt-sdk-25.12.6-x86-64_gcc-14.3.0_musl.Linux-x86_64.tar.zst
  - Pattern `openwrt-sdk-<ver>-<target>-<subtarget>_gcc-<gccver>_musl.Linux-x86_64.tar.zst`; gcc version differs per release.
- openwrt/gh-action-sdk (main @ f5813d30, files action.yml / entrypoint.sh / README.md / Dockerfile): VERIFIED
  - Composite action; inputs are **env vars**, not `with:`: `ARCH`, `ARTIFACTS_DIR`, `BUILD_LOG`, `CONTAINER`, `EXTRA_FEEDS`,
    `FEED_DIR`, **`FEEDNAME`** (not FEEDSNAME; default `action`), `IGNORE_ERRORS`, `INDEX` (1 = build index), `KEY_BUILD`
    (usign key, ipk feed), `PRIVATE_KEY` (apk feed key), `NO_DEFAULT_FEEDS`, `NO_REFRESH_CHECK`, `NO_SHFMT_CHECK`, `PACKAGES`, `V`, `BUILD`.
  - Dockerfile: `ARG CONTAINER=ghcr.io/openwrt/sdk`, `FROM $CONTAINER:$ARCH`.
  - The repo (FEED_DIR, default workspace) is added as `src-link $FEEDNAME /feed/`; packages are subdirs with a Makefile.
  - With PACKAGES set it runs `make package/<p>/check` (fails on bad hash), refresh check for patches/, and
    `shfmt -w -sr -s` on `files/*.init` (fails if reformatting changes them, unless NO_SHFMT_CHECK).
  - Output: `bin/` is moved to `$ARTIFACTS_DIR/bin/`; packages land in `bin/packages/<ARCH>/<FEEDNAME>/` (README example path
    `bin/packages/${{ matrix.arch }}/packages/*.ipk` is for FEEDNAME=packages). Feed dir from include/feeds.mk `FeedPackageDir`
    (`$(OUTPUT_DIR)/packages/$(ARCH_PACKAGES)/$(Package/$(1)/subdir)` when CONFIG_PER_FEED_REPO). VERIFIED
  - ghcr.io/openwrt/sdk tags (registry tag list): `x86_64-24.10.0 … x86_64-24.10.8`, `x86_64-v24.10.8`, `x86_64-24.10-SNAPSHOT`,
    `x86_64-openwrt-24.10`, `x86_64-25.12.0 … x86_64-25.12.6`, `x86_64-v25.12.6`, `x86_64-25.12-SNAPSHOT`, `x86_64-openwrt-25.12`,
    `x86_64-main`, `x86_64-SNAPSHOT`, `x86_64`. VERIFIED. Snapshot containers download the SDK via setup.sh (entrypoint comment). VERIFIED
    Which of `-openwrt-24.10` / `-24.10-SNAPSHOT` tracks what: UNVERIFIED; use the fixed `x86_64-24.10.8` / `x86_64-25.12.6` tags.
- Local install:
  - 24.10: `opkg install ./x.ipk` — opkg-lede (pin 38eccbb1) treats an argument ending in `.ipk`/`.opk`/`.deb` as a local file
    (`pkg_init_from_file(pkg, url)`). VERIFIED libopkg/opkg_download.c `opkg_prepare_url_for_install`
  - 25.12: `apk add --allow-untrusted ./x.apk` — `--allow-untrusted` is a global option ("Install packages with untrusted signature or no
    signature"); `apk add` treats an arg containing `.` that exists on disk as a file. VERIFIED apk-tools src/apk.c, doc/apk.8.scd, src/app_add.c
    Gotcha: apk refuses non-repository packages when root is tmpfs and no cache ("would be lost on next reboot ... use
    --force-non-repository"); normal overlay root is fine. VERIFIED (code); whether OpenWrt initramfs hits it: UNVERIFIED (expected yes)

---------------------------------------------------------------------------------------------------
## 5. .ipk layout (24.10 scripts/ipkg-build) — VERIFIED O24 scripts/ipkg-build
```
$TAR -X "$tmp_dir"/tarX --format=gnu --numeric-owner --sort=name -cpf - --mtime="$TIMESTAMP" . | gzip -n - > "$tmp_dir"/data.tar.gz
( cd "$pkg_dir"/$CONTROL && $TAR --format=gnu ... -cf - ... . | gzip -n - > "$tmp_dir"/control.tar.gz )
echo "2.0" > "$tmp_dir"/debian-binary
( cd "$tmp_dir" && $TAR --format=gnu --numeric-owner --sort=name -cf - --mtime="$TIMESTAMP" ./debian-binary ./data.tar.gz ./control.tar.gz | gzip -n - > "$pkg_file" )
```
Outer file = **gzip-compressed GNU tar** (not `ar`), members `./debian-binary` ("2.0"), `./data.tar.gz`, `./control.tar.gz`.
(Header comment still says "Requires: binutils-ar" — stale.)

---------------------------------------------------------------------------------------------------
## 6. Related packages / name clash

- `mesh11sd` (routing feed on 24.10 and 25.12; packages feed `net/mesh11sd` on master): 24.10 = 6.2.0-r1, 25.12 = 7.3.1-r1,
  conffile `/etc/config/mesh11sd`. Description 25.12: "Mesh11sd autonomously manages all aspects of an 802.11s mesh network. It functions
  as a service daemon. Mesh parameters are dynamically set across all nodes. ... Multiple upstream portals ... CPE mode". It uses 802.11s
  HWMP routing (not batman-adv); openwrt.org warns not to mix it with LuCI/manual mesh config in auto_config mode. VERIFIED R24/R25 mesh11sd/Makefile + archive docs
- Other batman-related: `alfred`, `batctl-*`, `kmod-batman-adv` (routing), `luci-proto-batman-adv` (luci). VERIFIED
- "omesh": no package dir or file path containing "omesh" in openwrt/openwrt (25.12 tree), packages (24.10, 25.12, master),
  routing (25.12, master), luci/telephony/video (master); GitHub code search in the openwrt org only hits old forum archives
  (openwrt/forum-old). VERIFIED for those trees. Third-party feeds / /etc/config name in other projects: UNVERIFIED.

---------------------------------------------------------------------------------------------------
## 7. Applying config

- `/sbin/wifi` (wifi-scripts, identical usage on 24.10 and 25.12): `Usage: $0 [config|up|down|reconf|reload|status|isup]`;
  `wifi_reload() { ubus call network reload }` -> **`wifi reload` exists on both**. `wifi` / `wifi up` = down, `ubus call network reload`, up.
  `wifi reconf` = network reload + reconf. `wifi detect` is deprecated (exits 1). VERIFIED O24/O25 files/sbin/wifi
- `/etc/init.d/network reload` -> `reload_service() { init_switch; ubus call network reload ...}`; `service_triggers` has
  `procd_add_reload_trigger network wireless`. VERIFIED O25 netifd files/etc/init.d/network
- `ubus call network reload` makes netifd re-read both /etc/config/network and /etc/config/wireless. VERIFIED (that is what wifi reload calls) 
- `reload_config` (procd, `package/system/procd/files/reload_config`): md5-compares `uci show` output per config with
  `/var/run/config.md5` and sends `config.change` events for changed packages -> procd triggers (network reload for network/wireless).
  25.12 also includes `/var/run/uci/*`. Only works after a baseline md5 exists (created at boot). VERIFIED O24/O25
- Recommended after `uci commit network wireless`: `reload_config` (or directly `/etc/init.d/network reload`, which also covers
  wireless). Changing a DSA bridge's port list may require `/etc/init.d/network restart` in practice: UNVERIFIED.
