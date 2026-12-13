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

# ---- fidelity with uci cli.c / list.c / file.c (pinned 24.10 + 25.12 commits)
rm -rf "$UCI_SAVE_DIR"
write_config net2 <<'CFG'
config interface 'loopback'
	option device 'lo'

config globals 'globals'
	option x 'y'

config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'lan1'
	list ports 'two words'
CFG
# anonymous names: cfg + %02x position + %04x djbhash(type); stable across calls
assert_eq "cfg030f15" "$(uci -n export net2 | sed -n "s/^config device '\(.*\)'$/\1/p")" "anon name like real uci"
assert_eq "cfg030f15" "$(uci -n export net2 | sed -n "s/^config device '\(.*\)'$/\1/p")" "anon name stable"
assert_uci "br-lan" net2.cfg030f15.name "address anon section by generated name"
# export without -n hides anonymous names; layout as file.c
uci export net2 >"$TEST_TMP/exp"
printf 'package net2\n\nconfig interface %s\n\toption device %s\n' "'loopback'" "'lo'" >"$TEST_TMP/exp.head"
assert_eq "$(cat "$TEST_TMP/exp.head")" "$(head -n 4 "$TEST_TMP/exp")" "export header"
assert_contains "$TEST_TMP/exp" "$(printf 'config device\n')" "anon section without name"
# get of a list quotes only elements with whitespace
assert_eq "lan1 'two words'" "$(uci get net2.cfg030f15.ports)" "list get quoting"
# show uses @type[idx] by default, real names with -X
assert_contains "$TEST_TMP/exp" "list ports 'two words'" "export list"
uci show net2 >"$TEST_TMP/show"
assert_contains "$TEST_TMP/show" "net2.@device[0].ports='lan1' 'two words'" "show ext name"
uci -X show net2 >"$TEST_TMP/showx"
assert_contains "$TEST_TMP/showx" "net2.cfg030f15.name='br-lan'" "show -X real name"
# changes: delta format
assert_eq "" "$(uci changes net2)" "no changes yet"
uci set "net2.globals.x=it's"
uci add_list net2.cfg030f15.ports=bat0
uci del_list net2.cfg030f15.ports=lan1
uci delete net2.loopback.device
uci set net2.n=interface
expect="net2.globals.x='it'\\''s'
net2.cfg030f15.ports+='bat0'
net2.cfg030f15.ports-='lan1'
-net2.loopback.device
net2.n='interface'"
assert_eq "$expect" "$(uci changes net2)" "changes format"
assert_rc 255 "two configs for changes is a usage error" -- uci changes net2 network
assert_rc 255 "two configs for commit is a usage error" -- uci commit net2 network
# set to empty deletes; on a missing option it is a no-op
uci set net2.globals.x=
assert_rc 1 "empty set deleted the option" -- uci -q get net2.globals.x
assert_rc 0 "empty set of a missing option" -- uci set net2.globals.nope=
assert_rc 1 "delete of a missing option fails" -- uci -q delete net2.globals.nope
# del_list on a plain option does nothing
uci set net2.n.proto=static
uci del_list net2.n.proto=static
assert_uci static net2.n.proto "del_list on option is a no-op"
uci commit net2
assert_eq "" "$(uci changes net2)" "commit clears changes"
assert_eq "" "$(head -n 1 "$UCI_CONFIG_DIR/net2")" "committed file starts with an empty line"
# injected failure
FAKEUCI_FAIL_ON='set net2.n.*' uci set net2.n.proto=dhcp 2>/dev/null && fail "FAKEUCI_FAIL_ON did not fail"
assert_uci static net2.n.proto "failed command changed nothing"
FAKEUCI_FAIL_ON='commit wireless' uci set net2.n.proto=dhcp || fail "FAKEUCI_FAIL_ON matched another command"
