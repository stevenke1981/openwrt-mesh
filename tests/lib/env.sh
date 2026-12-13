# shellcheck shell=sh
# Test environment helpers. Sourced by tests/run.sh before each case.
#
# setup_env creates a throw-away root under $TEST_TMP (made by run.sh with
# mktemp -d and removed after the case) and puts fakes first on PATH:
#   $TEST_ROOT/etc/config     UCI config dir used by the fake uci
#   $TEST_BIN                 fake executables (uci, and whatever a case adds)
# The code under test reads OMESH_ROOT as a prefix for every absolute path.
#
# omesh_env = setup_env + fakes for everything omesh calls (logger, batctl,
# iw, reload_config, wpa_supplicant, /etc/init.d/*), a batman_adv module,
# network devices lan1..lan4 wan eth0, and `om` to run the CLI.

setup_env() {
	TEST_ROOT="$TEST_TMP/root"
	TEST_BIN="$TEST_TMP/bin"
	mkdir -p "$TEST_ROOT/etc/config" "$TEST_ROOT/tmp" "$TEST_BIN"
	UCI_CONFIG_DIR="$TEST_ROOT/etc/config"
	UCI_SAVE_DIR="$TEST_ROOT/tmp/.uci"
	FAKEUCI_LOG="$TEST_TMP/uci.log"
	OMESH_ROOT="$TEST_ROOT"
	OMESH_LIB="$REPO/net/omesh/files/usr/lib/omesh"
	export TEST_ROOT TEST_BIN UCI_CONFIG_DIR UCI_SAVE_DIR FAKEUCI_LOG OMESH_ROOT OMESH_LIB
	: >"$FAKEUCI_LOG"
	: >"$TEST_TMP/calls.log"
	cat >"$TEST_BIN/uci" <<EOS
#!/bin/sh
exec "$PYTHON" "$REPO/tests/lib/fakeuci.py" "\$@"
EOS
	chmod +x "$TEST_BIN/uci"
	# TEST_SHELL may be several words ("busybox sh"): one wrapper, so every
	# caller can use "$OMESH_SH" quoted
	cat >"$TEST_BIN/omesh-sh" <<EOS
#!/bin/sh
exec ${TEST_SHELL:-sh} "\$@"
EOS
	chmod +x "$TEST_BIN/omesh-sh"
	OMESH_SH="$TEST_BIN/omesh-sh"
	TEST_PID=$$
	export OMESH_SH TEST_PID
	PATH="$TEST_BIN:$PATH"
	export PATH
}

# fake_cmd NAME [EXIT] [STDOUT]: an executable that logs its argv to
# $TEST_TMP/calls.log, prints STDOUT and exits with EXIT.
fake_cmd() {
	_name="$1"
	_rc="${2:-0}"
	_out="${3:-}"
	cat >"$TEST_BIN/$_name" <<EOS
#!/bin/sh
echo "$_name \$*" >>"$TEST_TMP/calls.log"
printf '%s' '$_out'
exit $_rc
EOS
	chmod +x "$TEST_BIN/$_name"
}

# fake_at PATH [EXIT]: like fake_cmd, at an absolute PATH (under TEST_ROOT)
fake_at() {
	mkdir -p "$(dirname "$1")"
	cat >"$1" <<EOS
#!/bin/sh
echo "${1#"$TEST_ROOT"} \$*" >>"$TEST_TMP/calls.log"
exit ${2:-0}
EOS
	chmod +x "$1"
}

# fake_wpa MESH_RC SAE_RC: /usr/sbin/wpa_supplicant -vmesh / -vsae
fake_wpa() {
	mkdir -p "$TEST_ROOT/usr/sbin"
	cat >"$TEST_ROOT/usr/sbin/wpa_supplicant" <<EOS
#!/bin/sh
echo "wpa_supplicant \$*" >>"$TEST_TMP/calls.log"
case "\$1" in
-vmesh) exit $1 ;;
-vsae) exit $2 ;;
esac
exit 1
EOS
	chmod +x "$TEST_ROOT/usr/sbin/wpa_supplicant"
}

# fake_iw MESH(1|0): `iw list` with or without "mesh point"
fake_iw() {
	_mp=""
	[ "$1" = 1 ] && _mp="$(printf '\t\t * mesh point')"
	cat >"$TEST_BIN/iw" <<EOS
#!/bin/sh
echo "iw \$*" >>"$TEST_TMP/calls.log"
[ "\$1" = list ] || exit 0
printf 'Wiphy phy0\n\tSupported interface modes:\n\t\t * IBSS\n\t\t * managed\n\t\t * AP\n'
[ -n "$_mp" ] && printf '%s\n' "$_mp"
printf '\tBand 1:\n\tvalid interface combinations:\n\t\t * #{ managed } <= 1, #{ AP, mesh point } <= 4,\n'
exit 0
EOS
	chmod +x "$TEST_BIN/iw"
}

omesh_env() {
	setup_env
	fake_cmd logger
	fake_cmd batctl
	# reload_config: logs whether omesh still held its lock and the umask
	cat >"$TEST_BIN/reload_config" <<'EOS'
#!/bin/sh
lk=free
[ -d "$TEST_ROOT/tmp/omesh/lock" ] && lk=held
echo "reload_config $* lock=$lk umask=$(umask)" >>"$TEST_TMP/calls.log"
exit 0
EOS
	chmod +x "$TEST_BIN/reload_config"
	fake_iw 1
	fake_wpa 0 0
	for _s in network dnsmasq odhcpd; do
		fake_at "$TEST_ROOT/etc/init.d/$_s"
	done
	fake_initd_omesh
	mkdir -p "$TEST_ROOT/sys/module/batman_adv"
	for _d in lan1 lan2 lan3 lan4 wan eth0 eth1; do
		mkdir -p "$TEST_ROOT/sys/class/net/$_d"
	done
	OMESH="$REPO/net/omesh/files/usr/sbin/omesh"
	export OMESH
	# /usr/sbin/omesh inside the root, for the init script
	mkdir -p "$TEST_ROOT/usr/sbin"
	cat >"$TEST_ROOT/usr/sbin/omesh" <<EOS
#!/bin/sh
exec "$OMESH_SH" "$OMESH" "\$@"
EOS
	chmod +x "$TEST_ROOT/usr/sbin/omesh"
}

# om ARGS...: run the CLI under the shell being tested
# fake_initd_omesh: /etc/init.d/omesh as procd would behave. start: the
# waiter "runs" (its pid file names the long-lived test shell) unless
# FAKE_WAITER=0; stop: it is gone. enabled: rc FAKE_ENABLED (default 0).
fake_initd_omesh() {
	mkdir -p "$TEST_ROOT/etc/init.d"
	cat >"$TEST_ROOT/etc/init.d/omesh" <<'EOS'
#!/bin/sh
echo "/etc/init.d/omesh $*" >>"$TEST_TMP/calls.log"
echo "umask $(umask)" >>"$TEST_TMP/umask.log"
run="$TEST_ROOT/tmp/omesh"
case "$1" in
start)
	tok="$(sed -n 's/^token=//p' "$TEST_ROOT/etc/omesh/pending" 2>/dev/null)"
	[ -n "$tok" ] && [ "${FAKE_WAITER:-1}" = 1 ] && echo "$TEST_PID" >"$run/waiter.$tok"
	;;
stop) rm -f "$run"/waiter.* ;;
enabled) exit "${FAKE_ENABLED:-0}" ;;
esac
exit 0
EOS
	chmod +x "$TEST_ROOT/etc/init.d/omesh"
}
om() {
	"$OMESH_SH" "$OMESH" "$@"
}

# om_rc EXPECTED_RC MESSAGE ARGS...: run, keep stdout/stderr in $TEST_TMP/out,err
om_rc() {
	_e="$1"
	_m="$2"
	shift 2
	om "$@" >"$TEST_TMP/out" 2>"$TEST_TMP/err"
	_r=$?
	[ "$_r" = "$_e" ] || fail "$_m: expected rc $_e got $_r; stderr: $(cat "$TEST_TMP/err")"
	return 0
}

# file_mode PATH: mode column of ls -ld, e.g. -rw-------
file_mode() {
	# shellcheck disable=SC2012  # only the mode column is used
	ls -ld "$1" | cut -c1-10
}

# modes_supported: does this host filesystem keep chmod 600? Probed once
# per case. On Linux it must (CI): there a failed probe is a test failure,
# so mode checks never pass silently.
MODES_OK=""
modes_supported() {
	if [ -z "$MODES_OK" ]; then
		MODES_OK=0
		if : >"$TEST_TMP/modecheck" && chmod 600 "$TEST_TMP/modecheck" &&
			[ "$(file_mode "$TEST_TMP/modecheck")" = "-rw-------" ]; then
			MODES_OK=1
		elif [ "$(uname -s)" = Linux ]; then
			fail "chmod 600 did not stick on Linux: mode checks cannot run"
		else
			echo "  note: this filesystem ignores chmod; file modes not checked" >&2
		fi
	fi
	[ "$MODES_OK" = 1 ]
}

# newest_backup: name of the newest backup dir (highest sequence number)
newest_backup() {
	find "$TEST_ROOT/etc/omesh/backup" -mindepth 1 -maxdepth 1 -type d | sed 's|.*/||' | sort -n | tail -n 1
}

# assert_mode PATH MODE MESSAGE: ls -ld mode column (skipped only where
# modes_supported says the host cannot keep modes)
assert_mode() {
	modes_supported || return 0
	[ -e "$1" ] || { fail "$3: $1 missing"; return 0; }
	[ "$(file_mode "$1")" = "$2" ] || fail "$3: $1 is $(file_mode "$1"), want $2"
	return 0
}

# write_config PKG: copy stdin to the UCI config file PKG.
write_config() {
	cat >"$UCI_CONFIG_DIR/$1"
}

# snapshot NAME: copy network wireless dhcp to $TEST_TMP/snap.NAME/
snapshot() {
	mkdir -p "$TEST_TMP/snap.$1"
	for _f in network wireless dhcp; do
		if [ -f "$UCI_CONFIG_DIR/$_f" ]; then
			cp "$UCI_CONFIG_DIR/$_f" "$TEST_TMP/snap.$1/$_f"
		fi
	done
}

# exports NAME: `uci export` of network wireless dhcp into $TEST_TMP/exp.NAME
exports() {
	for _f in network wireless dhcp; do
		uci export "$_f" 2>/dev/null
	done >"$TEST_TMP/exp.$1"
}

# same_files A B MESSAGE: two files equal (diff shown on failure)
same_files() {
	if ! cmp -s "$1" "$2"; then
		fail "$3"
		diff "$1" "$2" | head -n 40 >&2
	fi
	return 0
}

# ---------------------------------------------------------------- fixtures

# 24.10-style DSA default (config_generate): anonymous br-lan device with
# ports lan1..lan4, lan static, wan/wan6 on device 'wan'
fx_network_dsa() {
	write_config network <<'CFG'

config interface 'loopback'
	option device 'lo'
	option proto 'static'
	option ipaddr '127.0.0.1'
	option netmask '255.0.0.0'

config globals 'globals'
	option ula_prefix 'fd12:3456:789a::/48'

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

config interface 'wan6'
	option device 'wan'
	option proto 'dhcpv6'

CFG
}

# 25.12-style: lan address as a list with prefix length
fx_network_dsa_list_ip() {
	fx_network_dsa
	sed "s|	option ipaddr '192.168.1.1'|	list ipaddr '192.168.1.1/24'|; /option netmask '255.255.255.0'/d" \
		"$UCI_CONFIG_DIR/network" >"$TEST_TMP/n" && mv "$TEST_TMP/n" "$UCI_CONFIG_DIR/network"
}

# br-lan ports in the option form (whitespace separated; netifd accepts it)
fx_network_dsa_opt_ports() {
	fx_network_dsa
	awk '
		/^\tlist ports / { if (!done) print "\toption ports '"'"'lan1 lan2 lan3 lan4'"'"'"; done = 1; next }
		{ print }' "$UCI_CONFIG_DIR/network" >"$TEST_TMP/n" && mv "$TEST_TMP/n" "$UCI_CONFIG_DIR/network"
}

# single-port device: br-lan has only eth0
fx_network_single() {
	write_config network <<'CFG'

config interface 'loopback'
	option device 'lo'
	option proto 'static'
	option ipaddr '127.0.0.1'
	option netmask '255.0.0.0'

config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'eth0'

config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'

CFG
}

# bridge VLAN filtering: lan on br-lan.1
fx_network_bridge_vlan() {
	write_config network <<'CFG'

config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'lan1'
	list ports 'lan2'
	list ports 'lan3'
	list ports 'lan4'

config bridge-vlan
	option device 'br-lan'
	option vlan '1'
	list ports 'lan1:u*'
	list ports 'lan2:u*'
	list ports 'lan3:u*'
	list ports 'lan4:u*'

config interface 'lan'
	option device 'br-lan.1'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'

CFG
}

# swconfig target: switch + switch_vlan, lan bridge over eth0.1
fx_network_swconfig() {
	write_config network <<'CFG'

config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'eth0.1'

config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'

config interface 'wan'
	option device 'eth0.2'
	option proto 'dhcp'

config switch
	option name 'switch0'
	option reset '1'
	option enable_vlan '1'

config switch_vlan
	option device 'switch0'
	option vlan '1'
	option ports '1 2 3 4 0t'

config switch_vlan
	option device 'switch0'
	option vlan '2'
	option ports '5 0t'

CFG
}

fx_wireless() {
	write_config wireless <<'CFG'

config wifi-device 'radio0'
	option type 'mac80211'
	option path 'platform/soc/18000000.wifi'
	option band '2g'
	option channel '1'
	option htmode 'HE20'
	option country 'TW'

config wifi-iface 'default_radio0'
	option device 'radio0'
	option network 'lan'
	option mode 'ap'
	option ssid 'OpenWrt'
	option encryption 'sae'
	option key 'apsecret-0'

config wifi-device 'radio1'
	option type 'mac80211'
	option path 'platform/soc/18000000.wifi+1'
	option band '5g'
	option channel '36'
	option htmode 'HE80'
	option country 'TW'

config wifi-iface 'default_radio1'
	option device 'radio1'
	option network 'lan'
	option mode 'ap'
	option ssid 'OpenWrt'
	option encryption 'sae'
	option key 'apsecret-1'

CFG
}

fx_dhcp() {
	write_config dhcp <<'CFG'

config dnsmasq
	option domainneeded '1'
	option localise_queries '1'
	option local '/lan/'
	option domain 'lan'

config dhcp 'lan'
	option interface 'lan'
	option start '100'
	option limit '150'
	option leasetime '12h'
	option dhcpv4 'server'
	option dhcpv6 'server'
	option ra 'server'
	list ra_flags 'managed-config'
	list ra_flags 'other-config'

config dhcp 'wan'
	option interface 'wan'
	option ignore '1'

config odhcpd 'odhcpd'
	option maindhcp '0'
	option leasefile '/tmp/hosts/odhcpd'

CFG
}

# fx_omesh ROLE "RADIOS" "ETH_PORTS" [extra option lines...]
fx_omesh() {
	{
		echo "config mesh 'main'"
		echo "	option role '$1'"
		echo "	option mesh_id 'testmesh'"
		echo "	option encryption 'sae'"
		echo "	option key 'correct-horse-battery'"
		for _x in $2; do echo "	list radio '$_x'"; done
		for _x in $3; do echo "	list eth_port '$_x'"; done
		shift 3
		for _x in "$@"; do echo "	$_x"; done
	} >"$UCI_CONFIG_DIR/omesh"
}

# fx_all: DSA network + wireless + dhcp
fx_all() {
	fx_network_dsa
	fx_wireless
	fx_dhcp
}
