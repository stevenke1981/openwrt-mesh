# shellcheck shell=sh disable=SC2034,SC2154  # globals shared with config.sh/ucidump.sh/apply.sh
# Checks and the operation list (shared by check, plan, apply, remove).
#
# plan_compute MODE FORCE   MODE: check|apply|remove
#   $W/findings    OK/WARN/ERROR lines
#   $W/ops         ops to stage (see ucidump.sh), revert part first
#   $W/state.new   the state after apply
# Sets BR_SEC BR_NAME REACH. Returns the findings exit code.
#
# Everything is computed on dumps: generation 0 is the config as uci sees
# it now, generation 1 is generation 0 with omesh's previous changes
# reverted (from the state file). New ops are computed against generation 1,
# so apply = revert + apply and running it twice gives the same files.

# exists PATH (with $OMESH_ROOT prefix added by the caller)
sys_has_module() {
	[ -d "$OMESH_ROOT/sys/module/batman_adv" ] && return 0
	for _m in "$OMESH_ROOT"/lib/modules/*/batman-adv.ko; do
		[ -f "$_m" ] && return 0
	done
	return 1
}

# prior recording: once per pkg.sec.opt, from generation 1
RECORDED=""
rec_prior() { # PKG SEC OPT
	local key="$1.$2.$3" v
	case " $RECORDED " in *" $key "*) return 0 ;; esac
	RECORDED="$RECORDED $key"
	info_split "$(d_info "$W/$1.1" "$2" "$3")"
	case "$_ik" in
	'') printf 'opt\t%s\t%s\t%s\tabsent\n' "$1" "$2" "$3" ;;
	O | L)
		if [ "$_ik" = O ]; then
			printf 'opt\t%s\t%s\t%s\toption\n' "$1" "$2" "$3"
		else
			printf 'opt\t%s\t%s\t%s\tlist\n' "$1" "$2" "$3"
		fi
		while IFS= read -r v; do
			printf 'val\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$v"
		done <<EOF
$_iv
EOF
		;;
	esac >>"$W/state.new"
}

# own section: op + state record
own_section() { # PKG SEC TYPE
	op_emit "$OPS" section "$1" "$2" "" "$3"
	printf 'sec\t%s\t%s\n' "$1" "$2" >>"$W/state.new"
}

own_set() { # PKG SEC OPT VALUE
	op_emit "$OPS" set "$1" "$2" "$3" "$4"
}

# foreign option: record prior, set unless already that value
fset() { # PKG SEC OPT VALUE
	info_split "$(d_info "$W/$1.1" "$2" "$3")"
	[ "$_ik" = O ] && [ "$_iv" = "$4" ] && return 0
	rec_prior "$1" "$2" "$3"
	op_emit "$OPS" set "$1" "$2" "$3" "$4"
}

# foreign option: record prior, delete if present
fdel() { # PKG SEC OPT
	info_split "$(d_info "$W/$1.1" "$2" "$3")"
	[ -n "$_ik" ] || return 0
	rec_prior "$1" "$2" "$3"
	op_emit "$OPS" delete "$1" "$2" "$3" ""
}

in_lines() { # VALUE LINES
	printf '%s\n' "$2" | grep -qxF -- "$1"
}

# radio_checks: wifi-device, channel, country
radio_checks() {
	local wl r ch band
	wl="$W/wireless.1"
	for r in $RADIOS; do
		if [ "$(d_type "$wl" "$r")" != wifi-device ]; then
			finding ERROR config "radio '$r': no 'config wifi-device $r' in $OMESH_CONF/wireless"
			continue
		fi
		R_channel=""
		R_band=""
		R_country=""
		R_disabled=""
		eval "$(d_eval_sec "$wl" "$r" R_)"
		ch="$R_channel"
		band="$R_band"
		case "$ch" in
		'' | auto | 0) finding ERROR config "radio '$r': channel is '${ch:-unset}'; set a fixed channel (the same on every node), e.g. uci set wireless.$r.channel=36" ;;
		*[!0-9]*) finding ERROR config "radio '$r': channel '$ch' is not a number" ;;
		*)
			if [ "$band" != 6g ] && [ "$ch" -ge 52 ] && [ "$ch" -le 144 ]; then
				finding WARN config "radio '$r': channel $ch is a DFS channel; the mesh stops for at least 60 s after radar detection or a channel availability check"
			else
				finding OK config "radio '$r': channel $ch"
			fi
			;;
		esac
		[ -n "$R_country" ] ||
			finding WARN config "radio '$r': no country set (uci set wireless.$r.country=XX); the driver falls back to a restrictive world domain"
		[ "$R_disabled" = 1 ] &&
			finding WARN config "radio '$r' is disabled (wireless.$r.disabled=1); the mesh interface will not come up on it"
	done
}

prereq_checks() {
	local out
	if sys_has_module; then
		finding OK prereq "batman-adv kernel module available"
	else
		finding ERROR prereq "batman-adv kernel module not found (install kmod-batman-adv)"
	fi
	if command -v batctl >/dev/null 2>&1; then
		finding OK prereq "batctl present"
	else
		finding ERROR prereq "batctl not found (install batctl-default)"
	fi
	[ -n "$RADIOS" ] || return 0
	if [ "$ENC" = sae ]; then
		if [ -x "$OMESH_ROOT/usr/sbin/wpa_supplicant" ] &&
			"$OMESH_ROOT/usr/sbin/wpa_supplicant" -vmesh >/dev/null 2>&1 &&
			"$OMESH_ROOT/usr/sbin/wpa_supplicant" -vsae >/dev/null 2>&1; then
			finding OK prereq "wpa_supplicant supports mesh and SAE"
		else
			finding ERROR prereq "wpa_supplicant without mesh+SAE support: OpenWrt would bring the mesh up UNENCRYPTED. Replace wpad-basic-* with wpad-mesh-mbedtls (or wpad-mesh-openssl, wpad-mesh-wolfssl, or a full wpad-mbedtls/-openssl/-wolfssl)"
		fi
	fi
	out="$(iw list 2>/dev/null | awk '
		/Supported interface modes:/ { inb = 1; next }
		inb && /^\t\t \* / { if ($0 ~ /\* mesh point$/) m = 1; next }
		{ inb = 0 }
		END { if (m) print "yes" }')"
	if [ "$out" = yes ]; then
		finding OK prereq "a wireless phy supports 'mesh point' (radio to phy mapping not checked)"
	else
		finding WARN prereq "could not confirm 'mesh point' support with 'iw list'"
	fi
}

# lan_checks: the LAN interface and its bridge; sets LAN_DEV BR_SEC BR_NAME
lan_checks() {
	local n s base
	n="$W/network.1"
	BR_SEC=""
	BR_NAME=""
	LAN_DEV=""
	if [ "$(d_type "$n" "$LAN")" != interface ]; then
		finding ERROR config "lan_network '$LAN': no 'config interface $LAN' in $OMESH_CONF/network"
		return 1
	fi
	LAN_DEV="$(d_get "$n" "$LAN" device)"
	if [ -z "$LAN_DEV" ]; then
		finding ERROR config "network.$LAN has no 'device' option (the pre-21.02 'ifname'/'type bridge' syntax is not supported)"
		return 1
	fi
	if BR_SEC="$(bridge_sec "$n" "$LAN_DEV")"; then
		BR_NAME="$LAN_DEV"
	else
		base="${LAN_DEV%.*}"
		if [ "$base" != "$LAN_DEV" ] && bridge_sec "$n" "$base" >/dev/null; then
			finding ERROR config "network.$LAN uses '$LAN_DEV' (bridge VLAN filtering); not supported by omesh v0.1"
		else
			finding ERROR config "network.$LAN device '$LAN_DEV' is not a bridge defined by a 'config device' section with type 'bridge'"
		fi
		return 1
	fi
	for s in $(d_secs "$n" bridge-vlan); do
		if [ "$(d_get "$n" "$s" device)" = "$BR_NAME" ]; then
			finding ERROR config "bridge '$BR_NAME' uses bridge VLAN filtering (bridge-vlan section $s); not supported by omesh v0.1"
			return 1
		fi
	done
	return 0
}

# eth_checks: refusal matrix for Ethernet backhaul ports
eth_checks() {
	local n p s v ports remaining
	n="$W/network.1"
	[ -n "$ETH_PORTS" ] || return 0
	if [ -n "$(d_secs "$n" switch_vlan)" ]; then
		finding ERROR config "this device uses swconfig (switch_vlan sections): Ethernet backhaul is not supported there in v0.1; use radios only"
		return 1
	fi
	for p in $ETH_PORTS; do
		if [ -e "$OMESH_ROOT/sys/class/net/$p" ]; then
			finding OK config "eth_port '$p' exists"
		else
			finding ERROR config "eth_port '$p': no such network device (/sys/class/net/$p)"
		fi
		[ "$p" = "$LAN_DEV" ] && finding ERROR config "eth_port '$p' is the LAN device itself"
		for s in $(d_secs "$n" bridge-vlan); do
			d_words "$n" "$s" ports | while IFS= read -r v; do
				[ "${v%%:*}" = "$p" ] && echo x
			done | grep -q x &&
				finding ERROR config "eth_port '$p' is listed in bridge-vlan section $s; remove it there first (VLAN backhaul is not supported in v0.1)"
		done
		# (without a usable LAN bridge lan_checks already refused)
		[ -n "$BR_SEC" ] && for s in $(d_find "$n" device type bridge); do
			[ "$s" = "$BR_SEC" ] && continue
			in_lines "$p" "$(d_words "$n" "$s" ports)" &&
				finding ERROR config "eth_port '$p' is a port of bridge '$(d_get "$n" "$s" name)'; remove it there first"
		done
		for s in $(d_find "$n" interface device "$p"); do
			case "$s" in
			omesh_*) ;;
			*) finding WARN config "interface '$s' uses eth_port '$p'; apply sets network.$s.disabled=1" ;;
			esac
		done
	done
	[ -n "$BR_SEC" ] || return 0
	ports="$(d_words "$n" "$BR_SEC" ports)"
	remaining=""
	while IFS= read -r v; do
		[ -n "$v" ] || continue
		[ "$v" = bat0 ] && continue
		in_lines "$v" "$ETH_LINES" && continue
		remaining="$remaining $v"
	done <<EOF
$ports
EOF
	if [ -z "$remaining" ]; then
		if [ "$FORCE" = 1 ]; then
			finding WARN config "bridge '$BR_NAME' keeps no wired LAN port (--force)"
		else
			finding ERROR config "removing $ETH_PORTS from bridge '$BR_NAME' leaves it with no wired LAN port; you could lock yourself out (use --force if you really want this)"
		fi
	fi
}

# role_checks: node management and the DHCP server section
role_checks() {
	local dh s
	dh="$W/dhcp.1"
	DHCP_SEC=""
	if [ "$HAVE_DHCP" = 1 ]; then
		if [ "$(d_type "$dh" "$LAN")" = dhcp ]; then
			DHCP_SEC="$LAN"
		else
			for s in $(d_find "$dh" dhcp interface "$LAN"); do
				finding ERROR config "the DHCP server section for '$LAN' is dhcp.$s; omesh expects it to be named dhcp.$LAN"
			done
		fi
	fi
	if [ "$ROLE" = gateway ]; then
		if [ -z "$DHCP_SEC" ]; then
			finding WARN config "role 'gateway' but there is no dhcp.$LAN section: nothing serves DHCP to the mesh LAN"
		elif is_true "$(d_get "$dh" "$DHCP_SEC" ignore)"; then
			finding ERROR config "role 'gateway' but dhcp.$LAN.ignore=1: the gateway must serve DHCP to the mesh LAN"
		fi
	elif [ "$ROLE" = node ] && [ -z "$DHCP_SEC" ]; then
		finding WARN config "no dhcp.$LAN section: make sure no DHCP server runs for the LAN on this node"
	fi
	return 0
}

# target sections must not exist unless omesh made them (they are gone in gen 1 then)
target_checks() {
	local n wl r s p
	n="$W/network.1"
	wl="$W/wireless.1"
	d_type "$n" bat0 >/dev/null &&
		finding ERROR config "network.bat0 exists and was not created by omesh; remove or rename it first"
	for r in $RADIOS; do
		s="$(safe_name "$r")"
		d_type "$n" "omesh_m_$s" >/dev/null && finding ERROR config "network.omesh_m_$s exists and was not created by omesh"
		d_type "$wl" "omesh_$s" >/dev/null && finding ERROR config "wireless.omesh_$s exists and was not created by omesh"
	done
	for p in $ETH_PORTS; do
		s="$(safe_name "$p")"
		d_type "$n" "omesh_e_$s" >/dev/null && finding ERROR config "network.omesh_e_$s exists and was not created by omesh"
	done
	grep -q "^E$TAB$LAN$TAB" "$n" &&
		finding ERROR config "network.$LAN has an option with a multi-line value; omesh cannot record it"
	[ -n "$BR_SEC" ] && grep -q "^E$TAB$BR_SEC$TAB" "$n" &&
		finding ERROR config "the LAN bridge section has an option with a multi-line value; omesh cannot record it"
	[ -n "$DHCP_SEC" ] && grep -q "^E$TAB$DHCP_SEC$TAB" "$W/dhcp.1" &&
		finding ERROR config "dhcp.$DHCP_SEC has an option with a multi-line value; omesh cannot record it"
	return 0
}

# gen_apply: ops and state for the configured mesh (generation 1 based)
gen_apply() {
	local n r s p kind prior new v changed
	n="$W/network.1"
	OPS="$W/ops.apply"
	op_emit "$OPS" comment "" "" "" "apply"
	own_section network bat0 interface
	own_set network bat0 proto batadv
	own_set network bat0 routing_algo "$ROUTING_ALGO"
	own_set network bat0 bridge_loop_avoidance "$BLA"
	own_set network bat0 gw_mode "$GW_MODE"
	for r in $RADIOS; do
		s="$(safe_name "$r")"
		own_section network "omesh_m_$s" interface
		own_set network "omesh_m_$s" proto batadv_hardif
		own_set network "omesh_m_$s" master bat0
		own_set network "omesh_m_$s" mtu "$WIFI_MTU"
		own_section wireless "omesh_$s" wifi-iface
		own_set wireless "omesh_$s" device "$r"
		own_set wireless "omesh_$s" mode mesh
		own_set wireless "omesh_$s" mesh_id "$MESH_ID"
		own_set wireless "omesh_$s" encryption "$ENC"
		[ "$ENC" = sae ] && op_emit "$OPS" setkey wireless "omesh_$s" key ""
		own_set wireless "omesh_$s" mesh_fwding 0
		own_set wireless "omesh_$s" network "omesh_m_$s"
	done
	for p in $ETH_PORTS; do
		s="$(safe_name "$p")"
		own_section network "omesh_e_$s" interface
		own_set network "omesh_e_$s" proto batadv_hardif
		own_set network "omesh_e_$s" master bat0
		own_set network "omesh_e_$s" device "$p"
		[ -n "$ETH_MTU" ] && own_set network "omesh_e_$s" mtu "$ETH_MTU"
		for v in $(d_find "$n" interface device "$p"); do
			case "$v" in omesh_*) continue ;; esac
			fset network "$v" disabled 1
		done
	done

	# LAN bridge ports: eth ports out, bat0 in
	kind="$(d_kind "$n" "$BR_SEC" ports)"
	prior="$(d_words "$n" "$BR_SEC" ports)"
	new=""
	changed=0
	while IFS= read -r v; do
		[ -n "$v" ] || continue
		if in_lines "$v" "$ETH_LINES"; then
			changed=1
			continue
		fi
		new="${new:+$new$NL}$v"
	done <<EOF
$prior
EOF
	in_lines bat0 "$new" || { new="${new:+$new$NL}bat0"; changed=1; }
	if [ "$changed" = 1 ]; then
		{
			printf 'br\t%s\tkind\t%s\n' "$BR_NAME" "${kind:--}"
			[ -n "$prior" ] && printf '%s\n' "$prior" | while IFS= read -r v; do
				printf 'br\t%s\tprior\t%s\n' "$BR_NAME" "$v"
			done
			printf '%s\n' "$new" | while IFS= read -r v; do
				printf 'br\t%s\tpost\t%s\n' "$BR_NAME" "$v"
			done
		} >>"$W/state.new"
		if [ "$kind" = L ] && [ "$(d_vals "$n" "$BR_SEC" ports)" = "$prior" ]; then
			for p in $ETH_PORTS; do
				in_lines "$p" "$prior" && op_emit "$OPS" del_list network "$BR_SEC" ports "$p"
			done
			in_lines bat0 "$prior" || op_emit "$OPS" add_list network "$BR_SEC" ports bat0
		elif [ "$kind" = O ]; then
			# keep the option form: option ports 'lan1 lan2 bat0'
			write_list_ops "$OPS" network "$BR_SEC" ports "" O "$new"
		else
			write_list_ops "$OPS" network "$BR_SEC" ports "$kind" L "$new"
		fi
	fi

	if [ "$ROLE" = node ]; then
		fset network "$LAN" proto "$NODE_MGMT"
		if [ "$NODE_MGMT" = static ]; then
			fset network "$LAN" ipaddr "$NODE_IPADDR"
			fdel network "$LAN" netmask
			fdel network "$LAN" broadcast
			if [ -n "$NODE_GATEWAY" ]; then
				fset network "$LAN" gateway "$NODE_GATEWAY"
			else
				fdel network "$LAN" gateway
			fi
			if [ "$(d_vals "$n" "$LAN" dns)" != "$(printf '%s' "$NODE_DNS" | tr ' ' '\n')" ] ||
				{ [ -n "$NODE_DNS" ] && [ "$(d_kind "$n" "$LAN" dns)" != L ]; }; then
				rec_prior network "$LAN" dns
				[ -n "$(d_kind "$n" "$LAN" dns)" ] && op_emit "$OPS" delete network "$LAN" dns ""
				for v in $NODE_DNS; do
					op_emit "$OPS" add_list network "$LAN" dns "$v"
				done
			fi
		else
			for v in ipaddr netmask gateway broadcast dns; do
				fdel network "$LAN" "$v"
			done
		fi
		fdel network "$LAN" ip6assign
		if [ -n "$DHCP_SEC" ]; then
			fset dhcp "$DHCP_SEC" ignore 1
			# odhcpd ignores 'ignore'; an explicit mode other than disabled
			# keeps RA/DHCPv6 running (odhcpd src/config.c)
			fset dhcp "$DHCP_SEC" ra disabled
			fset dhcp "$DHCP_SEC" dhcpv6 disabled
			fset dhcp "$DHCP_SEC" ndp disabled
			v="$(d_get "$W/dhcp.1" "$DHCP_SEC" dhcpv4)" && [ "$v" != disabled ] &&
				fset dhcp "$DHCP_SEC" dhcpv4 disabled
		fi
	fi
	return 0
}

# reach_info: how to reach the node after apply
reach_info() {
	local ip
	if [ "$ROLE" = gateway ]; then
		ip="$(d_vals "$W/network.1" "$LAN" ipaddr | head -n 1)"
		REACH="unchanged LAN address${ip:+ $ip}"
	elif [ "$NODE_MGMT" = static ]; then
		REACH="${NODE_IPADDR%/*} (static, on the mesh LAN)"
	else
		REACH="the address the gateway's DHCP server gives it (see the gateway's DHCP leases)"
	fi
}

plan_compute() { # MODE FORCE
	local mode="$1" p _h
	FORCE="${2:-0}"
	ERR_CFG=0
	ERR_PRE=0
	RECORDED=""
	BR_SEC=""
	BR_NAME=""
	DHCP_SEC=""
	REACH=""
	: >"$W/findings"
	: >"$W/ops"
	: >"$W/ops.revert"
	: >"$W/ops.apply"
	printf 'omesh-state\t1\n' >"$W/state.new"
	HAVE_NET=0
	HAVE_WIFI=0
	HAVE_DHCP=0
	for p in network wireless dhcp; do
		udump "$p" "$W/$p.0"
		case $? in
		0) _h=1 ;;
		1) _h=0 ;;
		*)
			# 2: exists but unreadable (not reported as missing below)
			_h=2
			finding ERROR config "uci cannot read $OMESH_CONF/$p (syntax error?)"
			;;
		esac
		case "$p" in
		network) HAVE_NET="$_h" ;;
		wireless) HAVE_WIFI="$_h" ;;
		dhcp) HAVE_DHCP="$_h" ;;
		esac
	done
	if [ -f "$STATE_FILE" ] && [ "$(head -n 1 "$STATE_FILE")" != "omesh-state${TAB}1" ]; then
		finding ERROR config "$STATE_FILE has an unknown format (another omesh version?); omesh neither uses nor overwrites it"
		return "$EX_CONFIG"
	fi

	if [ -f "$STATE_FILE" ]; then
		op_emit "$W/ops.revert" comment "" "" "" "revert the previous omesh changes"
		state_revert_ops "$STATE_FILE" "$W/ops.revert"
		[ "$(wc -l <"$W/ops.revert")" -gt 1 ] || : >"$W/ops.revert"
	fi
	for p in $CONF_PKGS; do
		d_apply "$W/ops.revert" "$p" "$W/$p.0" >"$W/$p.1"
	done

	if [ "$mode" = remove ]; then
		findings_rc || return $?
		cat "$W/ops.revert" >"$W/ops"
		return 0
	fi

	config_load || return "$EX_CONFIG"
	if [ "$HAVE_NET" = 0 ]; then
		finding ERROR config "$OMESH_CONF/network does not exist"
	elif [ "$HAVE_NET" = 1 ]; then
		lan_checks
		eth_checks
	fi
	if [ -n "$RADIOS" ] && [ "$HAVE_WIFI" = 0 ]; then
		finding ERROR config "$OMESH_CONF/wireless does not exist"
	elif [ -n "$RADIOS" ] && [ "$HAVE_WIFI" = 1 ]; then
		radio_checks
	fi
	if [ -n "$ROLE" ]; then
		role_checks
	fi
	target_checks
	prereq_checks
	findings_rc || return $?

	gen_apply
	reach_info
	cat "$W/ops.revert" "$W/ops.apply" >"$W/ops"
	return 0
}
