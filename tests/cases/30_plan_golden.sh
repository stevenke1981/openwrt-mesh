# shellcheck shell=sh
# Golden `omesh plan` output for fixture configs. Plan changes nothing.
omesh_env
fx_all

# literal fragments shared by several expected outputs
bat0() {
	cat <<'X'
# apply
uci set network.bat0=interface
uci set network.bat0.proto='batadv'
uci set network.bat0.routing_algo='BATMAN_IV'
uci set network.bat0.bridge_loop_avoidance='1'
uci set network.bat0.gw_mode='off'
X
}
radio() { # NAME
	cat <<X
uci set network.omesh_m_$1=interface
uci set network.omesh_m_$1.proto='batadv_hardif'
uci set network.omesh_m_$1.master='bat0'
uci set network.omesh_m_$1.mtu='1532'
uci set wireless.omesh_$1=wifi-iface
uci set wireless.omesh_$1.device='$1'
uci set wireless.omesh_$1.mode='mesh'
uci set wireless.omesh_$1.mesh_id='testmesh'
uci set wireless.omesh_$1.encryption='sae'
uci set wireless.omesh_$1.key='***'
uci set wireless.omesh_$1.mesh_fwding='0'
uci set wireless.omesh_$1.network='omesh_m_$1'
X
}
eth() { # PORT
	cat <<X
uci set network.omesh_e_$1=interface
uci set network.omesh_e_$1.proto='batadv_hardif'
uci set network.omesh_e_$1.master='bat0'
uci set network.omesh_e_$1.device='$1'
X
}
commits() {
	printf 'uci commit network\nuci commit wireless\nuci commit dhcp\n'
}
node_dhcp_server_off() {
	cat <<'X'
uci set dhcp.lan.ignore='1'
uci set dhcp.lan.ra='disabled'
uci set dhcp.lan.dhcpv6='disabled'
uci set dhcp.lan.ndp='disabled'
uci set dhcp.lan.dhcpv4='disabled'
X
}

# golden NAME [plan options]: expected output in $TEST_TMP/want
# (not piped: a pipeline would run it in a subshell and lose FAILS)
golden() {
	_n="$1"
	shift
	mv "$TEST_TMP/want" "$TEST_TMP/want.$_n"
	om plan "$@" >"$TEST_TMP/got.$_n" 2>"$TEST_TMP/err.$_n" || fail "$_n: plan failed: $(cat "$TEST_TMP/err.$_n")"
	same_files "$TEST_TMP/want.$_n" "$TEST_TMP/got.$_n" "$_n: plan output differs"
	assert_not_contains "$TEST_TMP/got.$_n" "correct-horse-battery" "$_n: key in plan"
}

exports before

# 1. 24.10 DSA default, gateway, radio1 + lan4: LAN addressing untouched
fx_omesh gateway "radio1" "lan4"
{
	echo "# omesh plan: role gateway, 1 radio(s), 1 Ethernet port(s)"
	echo "# LAN bridge 'br-lan' is network.cfg030f15"
	bat0
	radio radio1
	eth lan4
	echo "uci del_list network.cfg030f15.ports='lan4'"
	echo "uci add_list network.cfg030f15.ports='bat0'"
	commits
} >"$TEST_TMP/want"
golden dsa_gateway

# 2. same, node with DHCP management: LAN becomes a DHCP client, servers off
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"
{
	echo "# omesh plan: role node, 1 radio(s), 1 Ethernet port(s)"
	echo "# LAN bridge 'br-lan' is network.cfg030f15"
	bat0
	radio radio1
	eth lan4
	echo "uci del_list network.cfg030f15.ports='lan4'"
	echo "uci add_list network.cfg030f15.ports='bat0'"
	echo "uci set network.lan.proto='dhcp'"
	echo "uci delete network.lan.ipaddr"
	echo "uci delete network.lan.netmask"
	echo "uci delete network.lan.ip6assign"
	node_dhcp_server_off
	commits
} >"$TEST_TMP/want"
golden dsa_node_dhcp

# 3. node with static management, 24.10 'option ipaddr' + netmask
fx_omesh node "radio0" "lan3 lan4" "option node_mgmt 'static'" "option node_ipaddr '192.168.1.2/24'" \
	"option node_gateway '192.168.1.1'" "list node_dns '192.168.1.1'" "list node_dns '9.9.9.9'"
{
	echo "# omesh plan: role node, 1 radio(s), 2 Ethernet port(s)"
	echo "# LAN bridge 'br-lan' is network.cfg030f15"
	bat0
	radio radio0
	eth lan3
	eth lan4
	echo "uci del_list network.cfg030f15.ports='lan3'"
	echo "uci del_list network.cfg030f15.ports='lan4'"
	echo "uci add_list network.cfg030f15.ports='bat0'"
	echo "uci set network.lan.ipaddr='192.168.1.2/24'"
	echo "uci delete network.lan.netmask"
	echo "uci set network.lan.gateway='192.168.1.1'"
	echo "uci add_list network.lan.dns='192.168.1.1'"
	echo "uci add_list network.lan.dns='9.9.9.9'"
	echo "uci delete network.lan.ip6assign"
	node_dhcp_server_off
	commits
} >"$TEST_TMP/want"
golden dsa_node_static

# 4. same with the 25.12 form 'list ipaddr 192.168.1.1/24' (no netmask)
fx_network_dsa_list_ip
fx_omesh node "radio0" "" "option node_mgmt 'static'" "option node_ipaddr '192.168.1.2/24'"
{
	echo "# omesh plan: role node, 1 radio(s), 0 Ethernet port(s)"
	echo "# LAN bridge 'br-lan' is network.cfg030f15"
	bat0
	radio radio0
	echo "uci add_list network.cfg030f15.ports='bat0'"
	echo "uci set network.lan.ipaddr='192.168.1.2/24'"
	echo "uci delete network.lan.ip6assign"
	node_dhcp_server_off
	commits
} >"$TEST_TMP/want"
golden dsa_node_static_list_ip
fx_network_dsa

# 5. the wan port as Ethernet backhaul: wan and wan6 get disabled
fx_omesh gateway "" "wan"
{
	echo "# omesh plan: role gateway, 0 radio(s), 1 Ethernet port(s)"
	echo "# LAN bridge 'br-lan' is network.cfg030f15"
	bat0
	eth wan
	echo "uci set network.wan.disabled='1'"
	echo "uci set network.wan6.disabled='1'"
	echo "uci add_list network.cfg030f15.ports='bat0'"
	commits
} >"$TEST_TMP/want"
golden wan_backhaul
assert_contains "$TEST_TMP/err.wan_backhaul" "WARN: interface 'wan' uses eth_port 'wan'; apply sets network.wan.disabled=1" "wan warning"

# 6. single LAN port: refused, unless --force
fx_network_single
fx_omesh gateway "radio1" "eth0"
om_rc 3 "single port refused" plan
assert_contains "$TEST_TMP/err" "leaves it with no wired LAN port" "single port message"
[ -s "$TEST_TMP/out" ] && fail "refused plan printed operations"
{
	echo "# omesh plan: role gateway, 1 radio(s), 1 Ethernet port(s)"
	echo "# LAN bridge 'br-lan' is network.cfg020f15"
	bat0
	radio radio1
	eth eth0
	echo "uci del_list network.cfg020f15.ports='eth0'"
	echo "uci add_list network.cfg020f15.ports='bat0'"
	commits
} >"$TEST_TMP/want"
golden single_port_force --force

# 7. bridge VLAN filtering: refused for radios and for ports
fx_network_bridge_vlan
fx_omesh gateway "radio1" ""
om_rc 3 "bridge-vlan radio-only refused" plan
assert_contains "$TEST_TMP/err" "bridge VLAN filtering" "bridge-vlan message"
fx_omesh gateway "" "lan4"
om_rc 3 "bridge-vlan port refused" plan
assert_contains "$TEST_TMP/err" "ERROR: eth_port 'lan4' is listed in bridge-vlan section" "bridge-vlan port message"

# 8. swconfig: Ethernet refused, radio-only fine
fx_network_swconfig
fx_omesh gateway "radio1" "eth0"
om_rc 3 "swconfig eth refused" plan
fx_omesh gateway "radio1" ""
{
	echo "# omesh plan: role gateway, 1 radio(s), 0 Ethernet port(s)"
	echo "# LAN bridge 'br-lan' is network.cfg010f15"
	bat0
	radio radio1
	echo "uci add_list network.cfg010f15.ports='bat0'"
	commits
} >"$TEST_TMP/want"
golden swconfig_radio_only
fx_network_dsa

# 9. br-lan ports in the option form: split on whitespace, kept as an option
fx_network_dsa_opt_ports
grep -qx "	option ports 'lan1 lan2 lan3 lan4'" "$UCI_CONFIG_DIR/network" || fail "option ports fixture"
exports before_opt
fx_omesh gateway "radio1" "lan4"
{
	echo "# omesh plan: role gateway, 1 radio(s), 1 Ethernet port(s)"
	echo "# LAN bridge 'br-lan' is network.cfg030f15"
	bat0
	radio radio1
	eth lan4
	echo "uci set network.cfg030f15.ports='lan1 lan2 lan3 bat0'"
	commits
} >"$TEST_TMP/want"
golden dsa_option_ports
fx_omesh gateway "radio1" "lan1 lan2 lan3 lan4"
om_rc 3 "option ports: all wired ports out" plan
assert_contains "$TEST_TMP/err" "leaves it with no wired LAN port" "option ports: no wired port left"
# lan4 also a port of another bridge, option form
cat >>"$UCI_CONFIG_DIR/network" <<'CFG'

config device
	option name 'br-x'
	option type 'bridge'
	option ports 'lan3 lan4'
CFG
fx_omesh gateway "radio1" "lan4"
om_rc 3 "option ports: port of another bridge" plan
assert_contains "$TEST_TMP/err" "eth_port 'lan4' is a port of bridge 'br-x'" "option ports: other bridge"
fx_network_dsa_opt_ports
exports after_opt
same_files "$TEST_TMP/exp.before_opt" "$TEST_TMP/exp.after_opt" "plan changed the option-form config"
fx_network_dsa

# plan changed nothing
exports after
same_files "$TEST_TMP/exp.before" "$TEST_TMP/exp.after" "plan changed the config"
[ -e "$TEST_ROOT/etc/omesh" ] && fail "plan created /etc/omesh"
grep -qE '^(set|add_list|del_list|delete|commit) ' "$FAKEUCI_LOG" && fail "plan ran a writing uci command"
true
