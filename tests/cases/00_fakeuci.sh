# shellcheck shell=sh
# Self-test of the fake uci so later failures are not blamed on it.
setup_env
write_config network <<'CFG'
config interface 'lan'
	option proto 'static'
	list ipaddr '192.168.1.1/24'

config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'lan1'
	list ports 'lan2'
CFG

assert_uci static network.lan.proto "get option"
assert_uci bridge 'network.@device[0].type' "anon section by index"
assert_uci 'lan1 lan2' 'network.@device[0].ports' "list get"
uci del_list 'network.@device[0].ports=lan2'
assert_uci lan1 'network.@device[0].ports' "del_list staged"
uci batch <<'B'
set network.bat0=interface
set network.bat0.proto='batadv'
add_list network.@device[0].ports='bat0'
B
assert_uci batadv network.bat0.proto "batch set staged"
grep -q bat0 "$UCI_CONFIG_DIR/network" && fail "not committed yet but file changed"
uci commit network
assert_contains "$UCI_CONFIG_DIR/network" "option proto 'batadv'" "commit wrote file"
assert_contains "$UCI_CONFIG_DIR/network" "list ports 'bat0'" "commit wrote list"
assert_rc 1 "missing entry" -- uci -q get network.nope.proto
id="$(uci add wireless wifi-iface)"
uci set "wireless.$id.mode=mesh"
assert_uci mesh "wireless.@wifi-iface[0].mode" "add anon section"
