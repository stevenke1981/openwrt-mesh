#!/bin/sh
# Install smoke test, run by .github/workflows/ci.yml inside the official
# OpenWrt rootfs container (docker.io/openwrt/rootfs:x86-64-<release>):
#
#   ci-smoke.sh install ipk|apk DIR   install DIR/omesh_*.ipk or DIR/omesh-*.apk
#   ci-smoke.sh plan                  write fixture configs, run `omesh plan`,
#                                     check its exit code and key lines
#
# In the container the real uci runs; this is the only place where it does
# before hardware. `plan` also runs on the host test suite with the fake uci
# (tests/cases/91_ci_smoke.sh, OMESH_ROOT=<temp root>, OMESH=<command>), so
# the expected lines follow the core's plan format.
#
# The container is not a router: no radios, no procd, kernel modules cannot
# be loaded. The fixture is therefore radio-only (an Ethernet port would need
# /sys/class/net/<port>) with encryption 'none' (no wpad-mesh in the image).
# The batman-adv check passes because it looks for
# /lib/modules/*/batman-adv.ko, which kmod-batman-adv installs (module not
# loaded); batctl comes from batctl-default.
set -u
ROOT="${OMESH_ROOT:-}"
OMESH="${OMESH:-omesh}"
CONF="$ROOT/etc/config"

die() {
	echo "ci-smoke: FAIL: $*" >&2
	exit 1
}

do_install() { # ipk|apk DIR
	mkdir -p /var/lock
	case "$1" in
	ipk)
		opkg update || die "opkg update"
		# install exit codes are only printed: postinst scripts of omesh and
		# the kmod dependency try to start services and load modules, which a
		# container cannot do. What must work is checked below.
		opkg install "$2"/omesh_*.ipk
		echo "ci-smoke: opkg install exit $?"
		opkg list-installed | grep '^omesh ' || die "omesh is not installed"
		;;
	apk)
		apk update || die "apk update"
		apk add --allow-untrusted "$2"/omesh-*.apk
		echo "ci-smoke: apk add exit $?"
		apk info -e omesh || die "omesh is not installed"
		;;
	*) die "usage: $0 install ipk|apk DIR" ;;
	esac
	# shellcheck disable=SC2086  # OMESH may be a command with arguments
	$OMESH help >/dev/null || die "omesh help"
}

write_fixtures() {
	mkdir -p "$CONF"
	# DSA layout as written by config_generate: anonymous bridge device
	cat >"$CONF/network" <<'CFG'

config interface 'loopback'
	option device 'lo'
	option proto 'static'
	option ipaddr '127.0.0.1'
	option netmask '255.0.0.0'

config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'lan1'
	list ports 'lan2'
	list ports 'lan3'
	list ports 'lan4'

config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'
	option ip6assign '60'

config interface 'wan'
	option device 'wan'
	option proto 'dhcp'
CFG
	cat >"$CONF/wireless" <<'CFG'

config wifi-device 'radio0'
	option type 'mac80211'
	option band '5g'
	option channel '36'
	option htmode 'HE80'
	option country 'DE'

config wifi-iface 'default_radio0'
	option device 'radio0'
	option network 'lan'
	option mode 'ap'
	option ssid 'OpenWrt'
	option encryption 'none'
CFG
	cat >"$CONF/dhcp" <<'CFG'

config dnsmasq
	option domain 'lan'

config dhcp 'lan'
	option interface 'lan'
	option start '100'
	option limit '150'
	option leasetime '12h'

config dhcp 'wan'
	option interface 'wan'
	option ignore '1'
CFG
	cat >"$CONF/omesh" <<'CFG'

config mesh 'main'
	option role 'gateway'
	option mesh_id 'omesh-ci'
	option encryption 'none'
	list radio 'radio0'
	option lan_network 'lan'
CFG
}

do_plan() {
	write_fixtures
	tmp="${TMPDIR:-/tmp}/ci-smoke.$$"
	mkdir -p "$tmp" || die "mkdir $tmp"
	for p in network wireless dhcp omesh; do
		md5sum <"$CONF/$p" >"$tmp/$p.md5"
	done
	# shellcheck disable=SC2086  # OMESH may be a command with arguments
	$OMESH plan >"$tmp/out" 2>"$tmp/err"
	rc=$?
	echo "ci-smoke: omesh plan exit $rc"
	echo "--- stdout"
	cat "$tmp/out"
	echo "--- stderr"
	cat "$tmp/err"
	[ "$rc" = 0 ] || die "omesh plan exit $rc (expected 0)"
	for line in \
		"uci set network.bat0=interface" \
		"uci set network.bat0.proto='batadv'" \
		"uci set network.omesh_m_radio0=interface" \
		"uci set network.omesh_m_radio0.proto='batadv_hardif'" \
		"uci set network.omesh_m_radio0.master='bat0'" \
		"uci set wireless.omesh_radio0=wifi-iface" \
		"uci set wireless.omesh_radio0.device='radio0'" \
		"uci set wireless.omesh_radio0.mode='mesh'" \
		"uci set wireless.omesh_radio0.mesh_id='omesh-ci'" \
		"uci set wireless.omesh_radio0.encryption='none'" \
		"uci set wireless.omesh_radio0.mesh_fwding='0'" \
		"uci set wireless.omesh_radio0.network='omesh_m_radio0'" \
		"uci commit network" \
		"uci commit wireless"; do
		grep -qxF "$line" "$tmp/out" || die "plan output lacks: $line"
	done
	# the anonymous bridge section: real uci names it cfgXXXXXX
	grep -qx "uci add_list network\.cfg[0-9a-f]*\.ports='bat0'" "$tmp/out" ||
		die "plan output lacks: uci add_list network.cfg*.ports='bat0'"
	grep -qx "# LAN bridge 'br-lan' is network\.cfg[0-9a-f]*" "$tmp/out" ||
		die "plan output lacks the LAN bridge line"
	if grep -q "\.key=" "$tmp/out"; then
		die "plan sets a key with encryption 'none'"
	fi
	grep -q "UNENCRYPTED" "$tmp/err" || die "no warning about the unencrypted mesh"
	for p in network wireless dhcp omesh; do
		[ "$(md5sum <"$CONF/$p")" = "$(cat "$tmp/$p.md5")" ] || die "plan changed $CONF/$p"
	done
	rm -r "$tmp"
	echo "ci-smoke: plan ok"
}

case "${1:-}" in
install)
	[ $# -eq 3 ] || die "usage: $0 install ipk|apk DIR"
	do_install "$2" "$3"
	;;
plan) do_plan ;;
*) die "usage: $0 install ipk|apk DIR | plan" ;;
esac
