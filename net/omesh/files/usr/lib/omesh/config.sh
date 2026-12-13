# shellcheck shell=sh disable=SC2034  # globals set here are used by plan.sh/apply.sh
# Load and validate /etc/config/omesh (section 'main').
#
# Sets: ROLE MESH_ID ENC RADIOS ETH_PORTS ROUTING_ALGO BLA GW_MODE WIFI_MTU
#       ETH_MTU LAN NODE_MGMT NODE_IPADDR NODE_GATEWAY NODE_DNS
#       (lists are space separated; their elements are validated to contain
#       no whitespace).
# The key is never kept in a variable here: key_check reads it, validates
# it and forgets it; op_run gets it from key_read at the last moment.

ERR_CFG=0
ERR_PRE=0

# finding LEVEL CLASS MESSAGE   LEVEL: OK|WARN|ERROR, CLASS: config|prereq
finding() {
	printf '%s\n' "$1: $3" >>"$W/findings"
	if [ "$1" = ERROR ]; then
		case "$2" in
		prereq) ERR_PRE=1 ;;
		*) ERR_CFG=1 ;;
		esac
	fi
	return 0
}

# findings_rc: EX_CONFIG if any config error, else EX_PREREQ, else 0
findings_rc() {
	if [ "$ERR_CFG" = 1 ]; then
		return "$EX_CONFIG"
	elif [ "$ERR_PRE" = 1 ]; then
		return "$EX_PREREQ"
	fi
	return 0
}

key_read() {
	uci -q get omesh.main.key
}

# safe_name NAME: the section-name-safe form ([a-z0-9_])
safe_name() {
	# shellcheck disable=SC2018,SC2019  # ASCII only, on purpose
	printf '%s' "$1" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_' '_'
}

is_ipv4() {
	case "$1" in
	*[!0-9.]* | *..* | .* | *.) return 1 ;;
	esac
	_o="$1"
	_n=0
	while [ -n "$_o" ]; do
		_p="${_o%%.*}"
		case "$_o" in *.*) _o="${_o#*.}" ;; *) _o="" ;; esac
		is_uint "$_p" && [ "${#_p}" -le 3 ] && [ "$_p" -le 255 ] || return 1
		_n=$((_n + 1))
	done
	[ "$_n" = 4 ]
}

is_ipv4_cidr() {
	case "$1" in
	*/*) ;;
	*) return 1 ;;
	esac
	_pl="${1#*/}"
	is_ipv4 "${1%/*}" && is_uint "$_pl" && [ "${#_pl}" -le 2 ] && [ "$_pl" -ge 1 ] && [ "$_pl" -le 32 ]
}

is_ipv6ish() {
	case "$1" in
	*:*) ;;
	*) return 1 ;;
	esac
	case "$1" in
	*[!0-9A-Fa-f:.]*) return 1 ;;
	esac
	return 0
}

# netdev / wifi-device names we accept: [A-Za-z0-9._-], 1..15 chars
is_ifname() {
	case "$1" in
	'' | . | .. | *[!A-Za-z0-9._-]* | -*) return 1 ;;
	????????????????*) return 1 ;;
	esac
	return 0
}

is_secname() {
	case "$1" in
	'' | *[!A-Za-z0-9_]*) return 1 ;;
	esac
	return 0
}

# cfg_list NAME: list (or option) values, one per line
cfg_list() {
	d_words "$W/omesh" main "$1"
}

# key_valid KEY: 8..63 printable ASCII characters
key_valid() {
	_kl="$(printf '%s' "$1" | wc -c | tr -d ' ')"
	[ "$_kl" -ge 8 ] && [ "$_kl" -le 63 ] || return 1
	case "$1" in
	*[![:print:]]*) return 1 ;;
	esac
	return 0
}

# key_check: validate the key without printing it
key_check() {
	_k="$(key_read)" || _k=""
	_kl="$(printf '%s' "$_k" | wc -c | tr -d ' ')"
	if [ -z "$_k" ]; then
		finding ERROR config "encryption 'sae' needs omesh.main.key (8..63 printable ASCII characters)"
	elif [ "$_kl" -lt 8 ] || [ "$_kl" -gt 63 ]; then
		finding ERROR config "omesh.main.key must be 8..63 characters long (it has $_kl)"
	else
		case "$_k" in
		*[![:print:]]*) finding ERROR config "omesh.main.key may only contain printable ASCII characters (no tab, newline or non-ASCII)" ;;
		*) finding OK config "key set ($_kl characters)" ;;
		esac
	fi
	_k=""
}

# config_load: read and validate; findings go to $W/findings
config_load() {
	udump omesh "$W/omesh"
	case $? in
	0) ;;
	1)
		finding ERROR config "$OMESH_CONF/omesh does not exist"
		return 1
		;;
	*)
		finding ERROR config "uci cannot read $OMESH_CONF/omesh (syntax error?)"
		return 1
		;;
	esac
	if [ "$(d_type "$W/omesh" main)" != mesh ]; then
		finding ERROR config "no 'config mesh main' section in $OMESH_CONF/omesh"
		return 1
	fi
	# one process for all plain options: CFG_<name>
	eval "$(d_eval_sec "$W/omesh" main CFG_)"
	# shellcheck disable=SC2154  # CFG_* come from the eval above
	{
		ROLE="${CFG_role:-}"
		MESH_ID="${CFG_mesh_id:-}"
		ENC="${CFG_encryption:-sae}"
		ROUTING_ALGO="${CFG_routing_algo:-BATMAN_IV}"
		BLA="${CFG_bridge_loop_avoidance:-1}"
		GW_MODE="${CFG_gw_mode:-off}"
		WIFI_MTU="${CFG_wifi_mtu:-1532}"
		ETH_MTU="${CFG_eth_mtu:-}"
		LAN="${CFG_lan_network:-lan}"
		NODE_MGMT="${CFG_node_mgmt:-}"
		NODE_IPADDR="${CFG_node_ipaddr:-}"
		NODE_GATEWAY="${CFG_node_gateway:-}"
	}
	RADIOS=""
	ETH_PORTS=""
	ETH_LINES=""
	NODE_DNS=""
	_bad=0
	for _kind in radio eth_port node_dns; do
		_acc=""
		while IFS= read -r _v; do
			[ -n "$_v" ] || continue
			case "$_kind" in
			radio) is_secname "$_v" || { finding ERROR config "radio '$_v' is not a valid wifi-device section name"; _bad=1; continue; } ;;
			eth_port) is_ifname "$_v" || { finding ERROR config "eth_port '$_v' is not a valid network device name"; _bad=1; continue; } ;;
			node_dns) is_ipv4 "$_v" || is_ipv6ish "$_v" || { finding ERROR config "node_dns '$_v' is not an IP address"; _bad=1; continue; } ;;
			esac
			case " $_acc " in
			*" $_v "*) finding WARN config "$_kind '$_v' listed twice" ;;
			*) _acc="${_acc:+$_acc }$_v" ;;
			esac
		done <<EOF
$(cfg_list "$_kind")
EOF
		case "$_kind" in
		radio) RADIOS="$_acc" ;;
		eth_port)
			ETH_PORTS="$_acc"
			# shellcheck disable=SC2086  # split on purpose (no whitespace in names)
			ETH_LINES="$(printf '%s\n' $_acc)"
			;;
		node_dns) NODE_DNS="$_acc" ;;
		esac
	done

	case "$ROLE" in
	gateway | node) ;;
	'') finding ERROR config "option role is required (gateway or node)" ;;
	*) finding ERROR config "role '$ROLE' is invalid (gateway or node)" ;;
	esac

	[ -n "$RADIOS$ETH_PORTS" ] || [ "$_bad" = 1 ] ||
		finding ERROR config "configure at least one 'list radio' or 'list eth_port'"

	# section-name-safe names must stay unique
	for _kind in radio eth_port; do
		_seen=""
		if [ "$_kind" = radio ]; then _l="$RADIOS"; else _l="$ETH_PORTS"; fi
		for _v in $_l; do
			_s="$(safe_name "$_v")"
			case " $_seen " in
			*" $_s "*) finding ERROR config "$_kind '$_v' maps to section name suffix '$_s' like another $_kind; rename one" ;;
			esac
			_seen="$_seen $_s"
		done
	done
	for _v in $ETH_PORTS; do
		[ "$_v" = bat0 ] && finding ERROR config "eth_port 'bat0' is the mesh interface itself"
	done

	if [ -n "$RADIOS" ]; then
		_ml="$(printf '%s' "$MESH_ID" | wc -c | tr -d ' ')"
		case "$MESH_ID" in
		'') finding ERROR config "option mesh_id is required (1..32 bytes)" ;;
		*[[:cntrl:]]*) finding ERROR config "mesh_id must not contain control characters" ;;
		*) [ "$_ml" -le 32 ] || finding ERROR config "mesh_id is $_ml bytes long (at most 32)" ;;
		esac
		case "$ENC" in
		sae) key_check ;;
		none) finding WARN config "encryption 'none': the wireless mesh is UNENCRYPTED; anyone in radio range can join your LAN" ;;
		*) finding ERROR config "encryption '$ENC' is invalid (sae or none)" ;;
		esac
	fi

	case "$ROUTING_ALGO" in
	BATMAN_IV) ;;
	BATMAN_V) finding WARN config "routing_algo BATMAN_V is allowed but untested with omesh" ;;
	*) finding ERROR config "routing_algo '$ROUTING_ALGO' is invalid (BATMAN_IV or BATMAN_V)" ;;
	esac
	case "$BLA" in
	0 | 1) ;;
	*) finding ERROR config "bridge_loop_avoidance must be 0 or 1" ;;
	esac
	case "$GW_MODE" in
	off | server | client) ;;
	*) finding ERROR config "gw_mode '$GW_MODE' is invalid (off, server or client)" ;;
	esac
	if ! is_uint "$WIFI_MTU" || [ "$WIFI_MTU" -lt 1280 ] || [ "$WIFI_MTU" -gt 2304 ]; then
		finding ERROR config "wifi_mtu '$WIFI_MTU' is invalid (1280..2304)"
	elif [ "$WIFI_MTU" -lt 1532 ] && [ -n "$RADIOS" ]; then
		finding WARN config "wifi_mtu $WIFI_MTU is below 1532: batman-adv will fragment full-size frames"
	fi
	if [ -n "$ETH_MTU" ]; then
		if ! is_uint "$ETH_MTU" || [ "$ETH_MTU" -lt 1280 ] || [ "$ETH_MTU" -gt 9000 ]; then
			finding ERROR config "eth_mtu '$ETH_MTU' is invalid (empty, or 1280..9000)"
		elif [ "$ETH_MTU" -gt 1500 ]; then
			finding WARN config "eth_mtu $ETH_MTU: many DSA switch ports cannot go above 1500 (check 'ip -d link show <port>', maxmtu)"
		fi
	fi
	is_secname "$LAN" || finding ERROR config "lan_network '$LAN' is not a valid interface name"

	if [ "$ROLE" = node ]; then
		case "$NODE_MGMT" in
		dhcp) ;;
		static)
			if [ -z "$NODE_IPADDR" ]; then
				finding ERROR config "node_mgmt 'static' needs node_ipaddr (e.g. 192.168.1.2/24)"
			elif ! is_ipv4_cidr "$NODE_IPADDR"; then
				finding ERROR config "node_ipaddr '$NODE_IPADDR' must be IPv4 with prefix length, e.g. 192.168.1.2/24"
			fi
			[ -z "$NODE_GATEWAY" ] || is_ipv4 "$NODE_GATEWAY" ||
				finding ERROR config "node_gateway '$NODE_GATEWAY' is not an IPv4 address"
			;;
		'') finding ERROR config "role 'node' needs node_mgmt (dhcp or static)" ;;
		*) finding ERROR config "node_mgmt '$NODE_MGMT' is invalid (dhcp or static)" ;;
		esac
	fi
	return 0
}
