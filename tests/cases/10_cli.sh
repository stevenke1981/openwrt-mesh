# shellcheck shell=sh
# CLI surface: help, usage errors, commands with nothing to do.
omesh_env
fx_all

om_rc 0 "help" help
assert_contains "$TEST_TMP/out" "Usage: omesh <command> [options]" "usage header"
for c in check plan apply confirm rollback remove status help; do
	grep -q "^  $c" "$TEST_TMP/out" || fail "usage lists $c"
done
om_rc 0 "--help" --help
om_rc 2 "no command" 
om_rc 2 "unknown command" bogus
assert_contains "$TEST_TMP/err" "unknown command 'bogus'" "names the bad command"
om_rc 2 "unknown apply option" apply --bogus
om_rc 2 "timeout too small" apply --rollback-timeout 5
om_rc 2 "timeout not a number" apply --rollback-timeout x
om_rc 2 "timeout missing" apply --rollback-timeout
om_rc 2 "timeout with a leading zero (octal in ash arithmetic)" apply --rollback-timeout 0300
om_rc 2 "rollback-wait with a bad token" rollback-wait '../x'
om_rc 2 "rollback --if-pending with a bad token" rollback --if-pending 'a b'
om_rc 2 "both rollback options" apply --no-rollback --rollback-timeout 60
om_rc 2 "if-pending without token" rollback --if-pending
om_rc 2 "confirm takes no options" confirm now
om_rc 2 "rollback-wait needs a token" rollback-wait
# nothing done yet
om_rc 6 "confirm with nothing pending" confirm
assert_contains "$TEST_TMP/err" "nothing is pending" "confirm message"
om_rc 6 "rollback without any backup" rollback
om_rc 0 "remove without state" remove
assert_contains "$TEST_TMP/out" "nothing to remove" "remove message"
om_rc 0 "status" status
assert_contains "$TEST_TMP/out" "pending: none" "status pending"
assert_contains "$TEST_TMP/out" "configured by omesh: nothing" "status state"
# an option error never touched anything
[ -d "$TEST_ROOT/etc/omesh" ] && fail "usage errors created /etc/omesh"
grep -qE '^(set|add_list|del_list|delete|commit) ' "$FAKEUCI_LOG" && fail "usage errors ran a writing uci command"
true
