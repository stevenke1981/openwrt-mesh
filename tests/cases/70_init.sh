# shellcheck shell=sh
# /etc/init.d/omesh: boot guard and the procd waiter instance.
omesh_env
fx_all
snapshot orig
exports orig
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"
INIT="$REPO/net/omesh/files/etc/init.d/omesh"
P="$TEST_ROOT/etc/omesh/pending"

head -n 1 "$INIT" | grep -qx '#!/bin/sh /etc/rc.common' || fail "init script shebang"
# after log (12), before dnsmasq/firewall/dropbear (19), network (20),
# odhcpd (35) on 24.10 and 25.12
grep -qx 'START=15' "$INIT" || fail "START=15 (after log 12, before dnsmasq 19)"
grep -qx 'USE_PROCD=1' "$INIT" || fail "USE_PROCD=1"

# run_init ACTION: source the init script with rc.common/procd stand-ins
run_init() {
	# shellcheck disable=SC2016  # expanded by the child shell
	"$OMESH_SH" -c '
		procd_open_instance() { echo "open $*" >>"$TEST_TMP/procd.log"; }
		procd_set_param() { echo "param $*" >>"$TEST_TMP/procd.log"; }
		procd_close_instance() { echo "close" >>"$TEST_TMP/procd.log"; }
		start() { start_service "$@"; }
		. "$1"
		"$2"' init "$INIT" "$1"
}

# start without pending: no instance
: >"$TEST_TMP/procd.log"
run_init start_service
[ -s "$TEST_TMP/procd.log" ] && fail "instance started without a pending apply"

# apply, then start: one instance running 'omesh rollback-wait TOKEN'
om_rc 0 "apply" apply
T="$(sed -n 's/^token=//p' "$P")"
: >"$TEST_TMP/procd.log"
run_init start_service
assert_contains "$TEST_TMP/procd.log" "open rollback" "instance opened"
assert_contains "$TEST_TMP/procd.log" "param command $TEST_ROOT/usr/sbin/omesh rollback-wait $T" "waiter command with token"
assert_contains "$TEST_TMP/procd.log" "close" "instance closed"

# boot with a pending apply: restore before the network starts, no waiter
: >"$TEST_TMP/procd.log"
run_init boot 2>"$TEST_TMP/boot.err"
[ -f "$P" ] && fail "boot kept the pending marker"
exports cur
same_files "$TEST_TMP/exp.orig" "$TEST_TMP/exp.cur" "boot did not restore the backup"
[ -s "$TEST_TMP/procd.log" ] && fail "boot started a waiter after restoring"
assert_contains "$TEST_TMP/calls.log" "logger -t omesh -- boot: the device restarted before 'omesh confirm'" "boot restore logged"
assert_not_contains "$TEST_TMP/calls.log" "/etc/init.d/network restart" "boot must not restart the network"

# boot twice in a row: second run does nothing
run_init boot 2>/dev/null
exports cur2
same_files "$TEST_TMP/exp.orig" "$TEST_TMP/exp.cur2" "second boot changed something"

# boot with the marker but its backup missing: marker dropped, config kept
om_rc 0 "apply 2" apply
snapshot applied
rm -rf "$TEST_ROOT/etc/omesh/backup/$(sed -n 's/^backup=//p' "$P")"
run_init boot 2>/dev/null
[ -f "$P" ] && fail "stale marker kept at boot"
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.applied/$f" "$UCI_CONFIG_DIR/$f" "boot without backup changed $f"
done

# after confirm, start creates no instance
om_rc 0 "apply 3" apply
om_rc 0 "confirm 3" confirm
: >"$TEST_TMP/procd.log"
run_init start_service
[ -s "$TEST_TMP/procd.log" ] && fail "instance started after confirm"
true
