# shellcheck shell=sh
# omesh check: findings and exit codes (refusal matrix).
omesh_env
fx_all
good() { fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"; }

good
om_rc 0 "valid config" check
assert_contains "$TEST_TMP/out" "check passed" "passed line"
assert_contains "$TEST_TMP/out" "OK: wpa_supplicant supports mesh and SAE" "sae ok"

# --- SAE support: wpa_supplicant -vmesh / -vsae
fake_wpa 1 0
om_rc 4 "no mesh support -> EX_PREREQ" check
assert_contains "$TEST_TMP/out" "ERROR: wpa_supplicant without mesh+SAE support" "sae error"
assert_contains "$TEST_TMP/out" "wpad-mesh-mbedtls" "names the wpad-mesh packages"
fake_wpa 0 1
om_rc 4 "no sae support -> EX_PREREQ" check
rm -f "$TEST_ROOT/usr/sbin/wpa_supplicant"
om_rc 4 "no wpa_supplicant -> EX_PREREQ" check
# encryption none: no wpa check, loud warning
: >"$TEST_TMP/calls.log"
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'" "option encryption 'none'"
om_rc 0 "encryption none passes" check
assert_contains "$TEST_TMP/out" "WARN: encryption 'none': the wireless mesh is UNENCRYPTED" "none warning"
assert_not_contains "$TEST_TMP/calls.log" "wpa_supplicant" "no wpa check for none"
# eth only: neither key nor wpa needed
fx_omesh node "" "lan4" "option node_mgmt 'dhcp'" "option key ''"
om_rc 0 "eth-only needs no key and no wpad" check
fake_wpa 0 0

# --- radios
good
uci set wireless.radio1.channel=auto && uci commit wireless
om_rc 3 "channel auto refused" check
assert_contains "$TEST_TMP/out" "ERROR: radio 'radio1': channel is 'auto'" "auto message"
uci delete wireless.radio1.channel && uci commit wireless
om_rc 3 "channel unset refused" check
uci set wireless.radio1.channel=100 && uci delete wireless.radio1.country && uci commit wireless
om_rc 0 "DFS channel only warns" check
assert_contains "$TEST_TMP/out" "WARN: radio 'radio1': channel 100 is a DFS channel" "DFS warning"
assert_contains "$TEST_TMP/out" "WARN: radio 'radio1': no country set" "country warning"
uci set wireless.radio1.channel=36 && uci set wireless.radio1.country=TW && uci commit wireless
fx_omesh node "radio7" "" "option node_mgmt 'dhcp'"
om_rc 3 "unknown radio" check
assert_contains "$TEST_TMP/out" "ERROR: radio 'radio7': no 'config wifi-device radio7'" "radio message"
fake_iw 0
good
om_rc 0 "mesh point unconfirmed only warns" check
assert_contains "$TEST_TMP/out" "WARN: could not confirm 'mesh point'" "iw warning"
fake_iw 1

# --- kernel module / batctl
rm -rf "$TEST_ROOT/sys/module/batman_adv"
om_rc 4 "no batman-adv module" check
assert_contains "$TEST_TMP/out" "kmod-batman-adv" "module message"
mkdir -p "$TEST_ROOT/sys/module/batman_adv"
if ! command -v batctl >/dev/null 2>&1 || [ "$(command -v batctl)" = "$TEST_BIN/batctl" ]; then
	rm -f "$TEST_BIN/batctl"
	om_rc 4 "no batctl" check
	assert_contains "$TEST_TMP/out" "batctl not found" "batctl message"
	fake_cmd batctl
fi

# --- Ethernet ports
fx_omesh node "" "lan9" "option node_mgmt 'dhcp'"
om_rc 3 "missing eth port" check
assert_contains "$TEST_TMP/out" "ERROR: eth_port 'lan9': no such network device" "missing port message"
fx_omesh node "" "lan1 lan2 lan3 lan4" "option node_mgmt 'dhcp'"
om_rc 3 "last wired port" check
assert_contains "$TEST_TMP/out" "leaves it with no wired LAN port" "last port message"
om_rc 0 "last wired port with --force" check --force
fx_omesh node "" "bat0" "option node_mgmt 'dhcp'"
om_rc 3 "bat0 as eth port" check

# --- roles
fx_omesh node "radio1" "lan4"
om_rc 3 "node without node_mgmt" check
assert_contains "$TEST_TMP/out" "ERROR: role 'node' needs node_mgmt" "node_mgmt message"
fx_omesh node "radio1" "lan4" "option node_mgmt 'static'"
om_rc 3 "static without node_ipaddr" check
assert_contains "$TEST_TMP/out" "needs node_ipaddr" "node_ipaddr message"
fx_omesh node "radio1" "lan4" "option node_mgmt 'static'" "option node_ipaddr '192.168.1.300/24'"
om_rc 3 "static with a bad address" check
fx_omesh node "radio1" "lan4" "option node_mgmt 'static'" "option node_ipaddr '192.168.1.2'"
om_rc 3 "static without prefix length" check
fx_omesh gateway "radio1" "lan4"
uci set dhcp.lan.ignore=1 && uci commit dhcp
om_rc 3 "gateway with dhcp ignore" check
assert_contains "$TEST_TMP/out" "ERROR: role 'gateway' but dhcp.lan.ignore=1" "gateway dhcp message"
uci delete dhcp.lan.ignore && uci commit dhcp
fx_omesh "" "radio1" ""
om_rc 3 "no role" check
fx_omesh gateway "" ""
om_rc 3 "neither radio nor eth port" check
assert_contains "$TEST_TMP/out" "configure at least one" "empty message"

# --- values
fx_omesh gateway "radio1" "" "option key 'short'"
om_rc 3 "short key" check
assert_not_contains "$TEST_TMP/out" "short'" "key not echoed"
fx_omesh gateway "radio1" "" "option key ''"
om_rc 3 "empty key with sae" check
fx_omesh gateway "radio1" "" "option key 'tab	inside the key'"
om_rc 3 "key with a tab" check
fx_omesh gateway "radio1" "" "option mesh_id 'this-mesh-id-is-much-longer-than-32-bytes'"
om_rc 3 "mesh_id too long" check
fx_omesh gateway "radio1" "" "option routing_algo 'OLSR'"
om_rc 3 "bad routing_algo" check
fx_omesh gateway "radio1" "" "option routing_algo 'BATMAN_V'"
om_rc 0 "BATMAN_V allowed" check
assert_contains "$TEST_TMP/out" "WARN: routing_algo BATMAN_V" "BATMAN_V warning"
fx_omesh gateway "radio1" "" "option gw_mode 'maybe'"
om_rc 3 "bad gw_mode" check
fx_omesh gateway "radio1" "" "option wifi_mtu '9999'"
om_rc 3 "bad wifi_mtu" check
fx_omesh gateway "radio1" "" "option eth_mtu 'big'"
om_rc 3 "bad eth_mtu" check
fx_omesh gateway "Radio1 radio1" ""
om_rc 3 "radio names that collide after mapping" check
assert_contains "$TEST_TMP/out" "maps to section name suffix 'radio1'" "collision message"
fx_omesh gateway "radio-1" ""
om_rc 3 "invalid radio name" check

# --- foreign sections omesh would create
fx_omesh gateway "radio1" "lan4"
uci set network.bat0=interface && uci set network.bat0.proto=batadv && uci commit network
om_rc 3 "foreign network.bat0" check
assert_contains "$TEST_TMP/out" "ERROR: network.bat0 exists and was not created by omesh" "bat0 message"
uci delete network.bat0 && uci commit network
uci set wireless.omesh_radio1=wifi-iface && uci commit wireless
om_rc 3 "foreign wireless.omesh_radio1" check
uci delete wireless.omesh_radio1 && uci commit wireless

# --- other bridges / VLANs / swconfig
uci add network device >/dev/null
uci set network.@device[-1].name=br-guest
uci set network.@device[-1].type=bridge
uci add_list network.@device[-1].ports=lan4
uci commit network
om_rc 3 "eth port in another bridge" check
assert_contains "$TEST_TMP/out" "ERROR: eth_port 'lan4' is a port of bridge 'br-guest'" "other bridge message"
fx_network_bridge_vlan
fx_omesh gateway "" "lan4"
om_rc 3 "bridge-vlan lists the port" check
assert_contains "$TEST_TMP/out" "is listed in bridge-vlan section" "bridge-vlan message"
fx_omesh gateway "radio1" ""
om_rc 3 "VLAN-filtering LAN bridge" check
fx_network_swconfig
fx_omesh gateway "" "eth0"
om_rc 3 "swconfig with eth port" check
assert_contains "$TEST_TMP/out" "uses swconfig" "swconfig message"
fx_omesh gateway "radio1" ""
om_rc 0 "swconfig radio-only is fine" check

# check never writes anything
exports before
om_rc 0 "final check" check
exports after
same_files "$TEST_TMP/exp.before" "$TEST_TMP/exp.after" "check changed the config"
[ -e "$TEST_ROOT/etc/omesh" ] && fail "check created /etc/omesh"
[ -z "$(uci changes network)$(uci changes wireless)" ] || fail "check left staged changes"

# --- channel '0' is not a fixed channel
fx_all
cp "$UCI_CONFIG_DIR/wireless" "$TEST_TMP/wireless.orig"
uci set wireless.radio1.channel=0
uci commit wireless
good
om_rc 3 "channel 0 refused" check
assert_contains "$TEST_TMP/out" "radio 'radio1': channel is '0'" "channel 0 message"
cp "$TEST_TMP/wireless.orig" "$UCI_CONFIG_DIR/wireless"

# --- eth_port '.' and '..' are not device names
for bad in . ..; do
	fx_omesh node "radio1" "$bad" "option node_mgmt 'dhcp'"
	om_rc 3 "eth_port '$bad' refused" check
	assert_contains "$TEST_TMP/out" "eth_port '$bad' is not a valid network device name" "eth_port '$bad' message"
done

# --- a gateway without dhcp.<lan> is warned about
cp "$UCI_CONFIG_DIR/dhcp" "$TEST_TMP/dhcp.orig"
uci delete dhcp.lan
uci commit dhcp
fx_omesh gateway "radio1" "lan4"
om_rc 0 "gateway without dhcp.lan" check
assert_contains "$TEST_TMP/out" "WARN: role 'gateway' but there is no dhcp.lan section" "gateway dhcp warning"
cp "$TEST_TMP/dhcp.orig" "$UCI_CONFIG_DIR/dhcp"

# --- a config uci cannot parse is not "missing"
good
cp "$UCI_CONFIG_DIR/network" "$TEST_TMP/network.orig"
printf 'config interface lan
	garbage here
' >>"$UCI_CONFIG_DIR/network"
om_rc 3 "unparsable network" check
assert_contains "$TEST_TMP/out" "uci cannot read $UCI_CONFIG_DIR/network" "network parse error message"
assert_not_contains "$TEST_TMP/out" "network does not exist" "parse error reported as missing"
cp "$TEST_TMP/network.orig" "$UCI_CONFIG_DIR/network"
cp "$UCI_CONFIG_DIR/omesh" "$TEST_TMP/omesh.orig"
printf 'garbage here
' >>"$UCI_CONFIG_DIR/omesh"
om_rc 3 "unparsable omesh" check
assert_contains "$TEST_TMP/out" "uci cannot read $UCI_CONFIG_DIR/omesh" "omesh parse error message"
cp "$TEST_TMP/omesh.orig" "$UCI_CONFIG_DIR/omesh"

# --- the shipped /etc/config/omesh: role and mesh_id must be set first
cp "$REPO/net/omesh/files/etc/config/omesh" "$UCI_CONFIG_DIR/omesh"
uci add_list omesh.main.radio=radio1
uci set omesh.main.key=correct-horse-battery
uci commit omesh
for c in check plan apply; do
	om_rc 3 "shipped config + radio + key: $c" "$c"
	cat "$TEST_TMP/out" "$TEST_TMP/err" >"$TEST_TMP/all"
	assert_contains "$TEST_TMP/all" "option role is required" "shipped config: $c names role"
done
[ -e "$TEST_ROOT/etc/omesh/pending" ] && fail "shipped config: apply ran without a role"
uci set omesh.main.role=gateway
uci commit omesh
om_rc 3 "shipped config + role" check
assert_contains "$TEST_TMP/out" "option mesh_id is required" "shipped config: names mesh_id"
assert_not_contains "$TEST_TMP/out" "option role is required" "shipped config: role set"
uci set omesh.main.mesh_id=testmesh
uci commit omesh
om_rc 0 "shipped config + role + mesh_id" check
true
