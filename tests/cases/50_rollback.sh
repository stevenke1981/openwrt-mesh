# shellcheck shell=sh
# Pending marker, rollback state machine, failure handling, boot guard.
omesh_env
fx_all
snapshot orig
exports orig
P="$TEST_ROOT/etc/omesh/pending"
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"

tok() { sed -n 's/^token=//p' "$P"; }
set_deadline() { # epoch
	sed "s/^deadline=.*/deadline=$1/" "$P" >"$P.t" && mv "$P.t" "$P"
}
is_orig() { # message
	exports cur
	same_files "$TEST_TMP/exp.orig" "$TEST_TMP/exp.cur" "$1"
}

# --- apply leaves a pending marker and arms the waiter
om_rc 0 "apply" apply
[ -f "$P" ] || fail "no pending marker"
T1="$(tok)"
[ -n "$T1" ] || fail "no token"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/omesh start" "waiter armed"
assert_contains "$TEST_TMP/out" "omesh confirm" "tells how to confirm"
grep -q "^backup=[0-9]" "$P" || fail "pending names a backup"
grep -q "^deadline=[0-9]" "$P" || fail "pending has a deadline"
assert_mode "$P" "-rw-------" "pending marker"
assert_mode "$TEST_ROOT/tmp/omesh/last-apply.log" "-rw-------" "last-apply.log"
assert_mode "$TEST_ROOT/tmp/omesh" "drwx------" "run dir"

# --- second apply / remove while pending
om_rc 7 "second apply while pending" apply
om_rc 7 "remove while pending" remove

# --- token mismatch does nothing
: >"$TEST_TMP/calls.log"
om_rc 0 "rollback with a wrong token" rollback --if-pending deadbeef
[ -f "$P" ] || fail "wrong token dropped the marker"
assert_uci batadv network.bat0.proto "wrong token rolled back"
assert_not_contains "$TEST_TMP/calls.log" "network restart" "wrong token restarted the network"
om_rc 0 "waiter with a wrong token" rollback-wait deadbeef
assert_uci batadv network.bat0.proto "old waiter rolled back"

# --- the waiter with the right token after its deadline rolls back
set_deadline "$(($(date +%s) - 1))"
om_rc 0 "waiter fires" rollback-wait "$T1"
[ -f "$P" ] && fail "marker left after rollback"
is_orig "waiter rollback did not restore the original files"
[ -e "$TEST_ROOT/etc/omesh/state" ] && fail "state left after rolling back the first apply"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/network restart" "network restarted"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/dnsmasq restart" "dnsmasq restarted"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/odhcpd restart" "odhcpd restarted"
om_rc 0 "the same waiter again does nothing" rollback-wait "$T1"

# --- confirm first -> the waiter does nothing, a later rollback --if-pending neither
om_rc 0 "apply 2" apply
T2="$(tok)"
[ "$T2" != "$T1" ] || fail "token reused"
set_deadline "$(($(date +%s) - 1))"
: >"$TEST_TMP/calls.log"
om_rc 0 "confirm" confirm
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/omesh stop" "confirm stops the waiter"
om_rc 0 "waiter after confirm" rollback-wait "$T2"
om_rc 0 "rollback --if-pending after confirm" rollback --if-pending "$T2"
assert_uci batadv network.bat0.proto "confirmed config kept"
om_rc 6 "second confirm" confirm
snapshot applied

# --- an old waiter must not roll back a newer apply
om_rc 0 "apply 3" apply
T3="$(tok)"
set_deadline "$(($(date +%s) - 1))"
om_rc 0 "old token" rollback --if-pending "$T2"
[ "$(tok)" = "$T3" ] || fail "old token touched the newer pending apply"
om_rc 0 "confirm 3" confirm

# --- uncommitted changes refuse apply
uci set network.lan.hostname=x
om_rc 3 "uncommitted network changes" apply
assert_contains "$TEST_TMP/err" "network has uncommitted changes" "uncommitted message"
uci revert network

# --- failure while committing restores everything
cp "$TEST_ROOT/etc/omesh/state" "$TEST_TMP/state.before"
snapshot before_fail
fx_omesh node "radio1" "lan3" "option node_mgmt 'dhcp'"
FAKEUCI_FAIL_ON='commit wireless' om_rc 5 "commit failure" apply
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.before_fail/$f" "$UCI_CONFIG_DIR/$f" "commit failure left $f changed"
done
same_files "$TEST_TMP/state.before" "$TEST_ROOT/etc/omesh/state" "commit failure left the new state"
[ -f "$P" ] && fail "pending left after a failed apply"
[ -z "$(uci changes network)$(uci changes wireless)$(uci changes dhcp)" ] || fail "staged changes left"
assert_contains "$TEST_TMP/err" "previous configuration was restored" "failure message"

# --- failure while staging
FAKEUCI_FAIL_ON='set wireless.omesh_radio1.mode=*' om_rc 5 "staging failure" apply
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.before_fail/$f" "$UCI_CONFIG_DIR/$f" "staging failure left $f changed"
done
[ -z "$(uci changes network)$(uci changes wireless)$(uci changes dhcp)" ] || fail "staged changes left after staging failure"
[ -f "$P" ] && fail "pending left after a staging failure"

# --- plain rollback (nothing pending): only with --force, after a safety
# backup; the name and age of the backup are shown
om_rc 0 "apply 4" apply
om_rc 0 "confirm 4" confirm
snapshot confirmed4
: >"$TEST_TMP/calls.log"
om_rc 6 "rollback without pending and without --force" rollback
assert_contains "$TEST_TMP/err" "rollback --force" "tells about --force"
newest="$(newest_backup)"
assert_contains "$TEST_TMP/err" "newest backup is $newest" "names the backup"
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.confirmed4/$f" "$UCI_CONFIG_DIR/$f" "rollback without --force changed $f"
done
assert_not_contains "$TEST_TMP/calls.log" "network restart" "rollback without --force restarted the network"
om_rc 0 "rollback --force without pending" rollback --force
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.before_fail/$f" "$UCI_CONFIG_DIR/$f" "rollback restored the wrong backup ($f)"
done
safety="$(newest_backup)"
assert_contains "$TEST_TMP/out" "saved as backup $safety" "safety backup named"
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.confirmed4/$f" "$TEST_ROOT/etc/omesh/backup/$safety/$f" "safety backup does not hold the confirmed $f"
done

# --- backups: newest 3 kept, mode 600 in a 700 dir (where the host has modes)
n=0
for b in "$TEST_ROOT"/etc/omesh/backup/*; do [ -d "$b" ] && n=$((n + 1)); done
[ "$n" = 3 ] || fail "expected 3 backups, got $n"
for f in "$TEST_ROOT"/etc/omesh/backup/*/* "$TEST_ROOT/etc/omesh/state"; do
	assert_mode "$f" "-rw-------" "backup/state file"
done
for d in "$TEST_ROOT"/etc/omesh/backup "$TEST_ROOT"/etc/omesh/backup/*/ "$TEST_ROOT/etc/omesh"; do
	assert_mode "${d%/}" "drwx------" "backup dir"
done

# --- boot guard
restore() { for f in network wireless dhcp; do cp "$TEST_TMP/snap.orig/$f" "$UCI_CONFIG_DIR/$f"; done; rm -rf "$TEST_ROOT/etc/omesh"; }
restore
om_rc 0 "apply for boot" apply
om_rc 0 "boot guard with marker and backup" boot-guard
[ -f "$P" ] && fail "boot guard kept the marker"
is_orig "boot guard did not restore the backup"
om_rc 0 "apply for boot 2" apply
snapshot applied2
rm -rf "$TEST_ROOT/etc/omesh/backup/$(sed -n 's/^backup=//p' "$P")"
om_rc 0 "boot guard with marker, backup missing" boot-guard
[ -f "$P" ] && fail "stale marker kept"
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.applied2/$f" "$UCI_CONFIG_DIR/$f" "boot guard changed $f without a backup"
done
assert_contains "$TEST_TMP/err" "stale pending marker" "stale marker logged"
om_rc 0 "boot guard without marker" boot-guard
for f in network wireless dhcp; do
	same_files "$TEST_TMP/snap.applied2/$f" "$UCI_CONFIG_DIR/$f" "boot guard without marker changed $f"
done

# --- rollback with the marker but its backup gone
om_rc 0 "apply 5" apply
rm -rf "$TEST_ROOT/etc/omesh/backup/$(sed -n 's/^backup=//p' "$P")"
om_rc 6 "rollback without the pending backup" rollback
[ -f "$P" ] && fail "marker kept although its backup is gone"
true
