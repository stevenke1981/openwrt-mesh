# shellcheck shell=sh
# apply is idempotent, re-apply leaves no leftovers, remove restores.
omesh_env
fx_all
snapshot orig
exports orig

restore_orig() {
	for _f in network wireless dhcp; do
		cp "$TEST_TMP/snap.orig/$_f" "$UCI_CONFIG_DIR/$_f"
	done
	rm -rf "$TEST_ROOT/etc/omesh" "$UCI_SAVE_DIR"
}

apply_ok() { # message [apply options]
	_am="$1"
	shift
	om_rc 0 "$_am: apply" apply "$@"
	if [ -f "$TEST_ROOT/etc/omesh/pending" ]; then
		om_rc 0 "$_am: confirm" confirm
	fi
}

# --- apply twice -> identical files
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"
apply_ok "first"
assert_uci batadv network.bat0.proto "bat0 created"
assert_uci "lan1 lan2 lan3 bat0" network.@device[0].ports "lan4 out, bat0 in"
assert_uci lan4 network.omesh_e_lan4.device "eth hardif"
assert_uci bat0 network.omesh_m_radio1.master "wifi hardif"
assert_uci omesh_m_radio1 wireless.omesh_radio1.network "wifi-iface network"
assert_uci 0 wireless.omesh_radio1.mesh_fwding "mesh_fwding 0"
assert_uci dhcp network.lan.proto "node uses dhcp"
assert_uci 1 dhcp.lan.ignore "dhcp ignore"
assert_uci disabled dhcp.lan.ra "odhcpd RA off"
snapshot a1
apply_ok "second"
snapshot a2
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.a1/$f" "$TEST_TMP/snap.a2/$f" "apply twice: $f differs"
done
cp "$TEST_ROOT/etc/omesh/state" "$TEST_TMP/state.a2"

# --- change the eth_port list, apply -> same as a fresh apply of that config
fx_omesh node "radio1" "lan2 wan" "option node_mgmt 'dhcp'"
apply_ok "changed ports"
snapshot changed
restore_orig
apply_ok "fresh"
snapshot fresh
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.fresh/$f" "$TEST_TMP/snap.changed/$f" "re-apply with other ports: $f has leftovers"
done
assert_not_contains "$UCI_CONFIG_DIR/network" "omesh_e_lan4" "old hardif gone"
assert_uci "lan1 lan3 lan4 bat0" network.@device[0].ports "ports after change"
assert_uci 1 network.wan.disabled "wan disabled when used as backhaul"

# --- remove -> network/wireless/dhcp equal to the originals
om_rc 0 "remove" remove --no-rollback
exports removed
same_files "$TEST_TMP/exp.orig" "$TEST_TMP/exp.removed" "remove did not restore the original config"
[ -e "$TEST_ROOT/etc/omesh/state" ] && fail "state left after remove"
[ -e "$TEST_ROOT/etc/omesh/pending" ] && fail "pending left after --no-rollback"

# --- node static with 25.12 'list ipaddr', DNS list, port in the middle
fx_network_dsa_list_ip
exports orig2
fx_omesh node "radio0 radio1" "lan2" "option node_mgmt 'static'" "option node_ipaddr '192.168.1.2/24'" \
	"option node_gateway '192.168.1.1'" "list node_dns '192.168.1.1'" "list node_dns '1.1.1.1'"
apply_ok "static"
assert_uci "192.168.1.2/24" network.lan.ipaddr "static address"
assert_uci "192.168.1.1 1.1.1.1" network.lan.dns "dns list"
assert_uci "lan1 lan3 lan4 bat0" network.@device[0].ports "lan2 out"
apply_ok "static again"
om_rc 0 "remove static" remove
om_rc 0 "confirm remove" confirm
exports removed2
same_files "$TEST_TMP/exp.orig2" "$TEST_TMP/exp.removed2" "remove (list ipaddr, middle port) did not restore"
assert_contains "$UCI_CONFIG_DIR/network" "list ipaddr '192.168.1.1/24'" "list form restored"

# --- a change made after apply survives remove; only omesh's part goes back
fx_network_dsa
fx_omesh gateway "" "lan4"
apply_ok "gateway"
uci del_list network.@device[0].ports=lan1
uci set network.lan.hostname=mine
uci commit network
om_rc 0 "remove after user edit" remove --no-rollback
assert_uci "lan2 lan3 lan4" network.@device[0].ports "lan1 stays removed, lan4 back, bat0 gone"
assert_uci mine network.lan.hostname "user option kept"
assert_rc 1 "bat0 gone" -- uci -q get network.bat0

# --- br-lan ports in the option form: apply keeps the form, remove restores it
restore_orig
fx_network_dsa_opt_ports
exports orig_opt
fx_omesh gateway "radio1" "lan4"
apply_ok "option ports"
assert_contains "$UCI_CONFIG_DIR/network" "	option ports 'lan1 lan2 lan3 bat0'" "option form kept, lan4 out, bat0 in"
assert_not_contains "$UCI_CONFIG_DIR/network" "list ports" "no list form"
snapshot opt1
apply_ok "option ports again"
same_files "$TEST_TMP/snap.opt1/network" "$UCI_CONFIG_DIR/network" "option ports: re-apply differs"
om_rc 0 "option ports: remove" remove --no-rollback
exports removed_opt
same_files "$TEST_TMP/exp.orig_opt" "$TEST_TMP/exp.removed_opt" "option ports: remove did not restore the option form"
# a port the user took out after apply stays out
apply_ok "option ports 2"
uci set network.@device[0].ports='lan1 lan2 bat0'
uci commit network
om_rc 0 "option ports: remove after user edit" remove --no-rollback
assert_contains "$UCI_CONFIG_DIR/network" "	option ports 'lan1 lan2 lan4'" "option ports: lan3 stays out, lan4 back"

# --- a state record whose section is gone: remove skips it, undoes the rest
restore_orig
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"
apply_ok "vanish"
uci delete dhcp.lan
uci delete network.omesh_e_lan4
uci commit dhcp
uci commit network
om_rc 0 "remove with vanished sections" remove --no-rollback
assert_contains "$TEST_TMP/err" "dhcp.lan no longer exists" "vanished section noted"
assert_rc 1 "bat0 gone after vanish" -- uci -q get network.bat0
assert_uci static network.lan.proto "lan proto restored"
[ -e "$TEST_ROOT/etc/omesh/state" ] && fail "state left after remove with vanished sections"

# --- a state file of an unknown format: remove and apply refuse, file kept
restore_orig
apply_ok "unknown state"
printf 'omesh-state\t9\nsec\tnetwork\tbat0\n' >"$TEST_ROOT/etc/omesh/state"
cp "$TEST_ROOT/etc/omesh/state" "$TEST_TMP/state.unknown"
snapshot unknown
om_rc 3 "remove with an unknown state format" remove --no-rollback
assert_contains "$TEST_TMP/err" "unknown format" "unknown format message"
same_files "$TEST_TMP/state.unknown" "$TEST_ROOT/etc/omesh/state" "remove touched the unknown state"
om_rc 3 "apply with an unknown state format" apply --no-rollback
same_files "$TEST_TMP/state.unknown" "$TEST_ROOT/etc/omesh/state" "apply touched the unknown state"
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.unknown/$f" "$UCI_CONFIG_DIR/$f" "unknown state: $f changed"
done
restore_orig

# --- --no-reload does not reload; default does
: >"$TEST_TMP/calls.log"
apply_ok "no reload" --no-reload
assert_not_contains "$TEST_TMP/calls.log" "reload_config" "--no-reload"
om_rc 0 "remove" remove --no-rollback
assert_contains "$TEST_TMP/calls.log" "reload_config" "remove reloads"
true
