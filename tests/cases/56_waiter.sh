# shellcheck shell=sh
# The rollback timer: real deadlines, liveness, locks, signals, umask.
omesh_env
fx_all
snapshot orig
exports orig
P="$TEST_ROOT/etc/omesh/pending"
R="$TEST_ROOT/tmp/omesh"
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"

tok() { sed -n 's/^token=//p' "$P"; }
set_deadline() { # epoch
	sed "s/^deadline=.*/deadline=$1/" "$P" >"$P.t" && mv "$P.t" "$P"
}
is_orig() { # message
	exports cur
	same_files "$TEST_TMP/exp.orig" "$TEST_TMP/exp.cur" "$1"
}
reset() {
	for _f in network wireless dhcp; do
		cp "$TEST_TMP/snap.orig/$_f" "$UCI_CONFIG_DIR/$_f"
	done
	rm -rf "$TEST_ROOT/etc/omesh" "$UCI_SAVE_DIR"
}
# gone PID: wait up to 10 s for PID to exit
gone() {
	_g=0
	while kill -0 "$1" 2>/dev/null; do
		_g=$((_g + 1))
		[ "$_g" -le 10 ] || return 1
		sleep 1
	done
	return 0
}

# --- a real deadline (an epoch has 10 digits) is waited for (300 s: the
# deadline is set before staging, which is slow on a loaded test host)
om_rc 0 "apply" apply --rollback-timeout 300
T="$(tok)"
OMESH_WAIT_STEP=1 om rollback-wait "$T" >/dev/null 2>&1 &
wpid=$!
sleep 3
[ -f "$P" ] || fail "the waiter fired long before its deadline"
assert_uci batadv network.bat0.proto "the waiter rolled back early"
om_rc 0 "confirm while the waiter waits" confirm
gone "$wpid" || fail "the waiter did not exit after confirm"
assert_uci batadv network.bat0.proto "confirmed config kept"

# --- apply releases the lock before the reload; service calls get umask 022
reset
: >"$TEST_TMP/calls.log"
: >"$TEST_TMP/umask.log"
om_rc 0 "apply (reload)" apply
assert_contains "$TEST_TMP/calls.log" "lock=free umask=0022" "reload_config runs without the lock, umask 022"
assert_contains "$TEST_TMP/umask.log" "umask 0022" "init script runs with umask 022"
assert_not_contains "$TEST_TMP/umask.log" "umask 0077" "init script inherited umask 077"

# --- status tells whether the waiter runs
T="$(tok)"
om_rc 0 "status (waiter alive)" status
assert_contains "$TEST_TMP/out" "rollback timer: running (pid $TEST_PID)" "status: waiter running"
rm -f "$R/waiter.$T"
om_rc 0 "status (waiter gone)" status
assert_contains "$TEST_TMP/out" "rollback timer: NOT running" "status: waiter not running"
om_rc 0 "confirm" confirm

# --- apply warns when the init script is not enabled
reset
FAKE_ENABLED=1
export FAKE_ENABLED
om_rc 0 "apply (init script disabled)" apply
unset FAKE_ENABLED
assert_contains "$TEST_TMP/err" "/etc/init.d/omesh is not enabled" "not-enabled warning"
om_rc 0 "confirm" confirm

# --- procd start "succeeds" but no waiter runs: the background fallback
reset
FAKE_WAITER=0
export FAKE_WAITER
om_rc 0 "apply (no procd waiter)" apply --rollback-timeout 300
unset FAKE_WAITER
T="$(tok)"
assert_contains "$TEST_TMP/err" "did not start; starting it in the background" "fallback used"
assert_not_contains "$TEST_TMP/err" "the rollback timer is not running" "fallback waiter runs"
bpid="$(cat "$R/waiter.$T" 2>/dev/null)"
if [ -n "$bpid" ] && [ "$bpid" != "$TEST_PID" ] && kill -0 "$bpid" 2>/dev/null; then
	om_rc 0 "confirm (background waiter)" confirm
	gone "$bpid" || fail "the background waiter did not exit after confirm"
else
	fail "no live background waiter (pid file: '$bpid')"
	om_rc 0 "confirm" confirm
fi
[ -e "$R/waiter.$T" ] && fail "waiter pid file left"

# --- a lock without a pid (holder killed after mkdir) is broken by the waiter
reset
om_rc 0 "apply (pid-less lock)" apply
T="$(tok)"
set_deadline "$(($(date +%s) - 1))"
mkdir "$R/lock"
OMESH_LOCK_WAIT=1
export OMESH_LOCK_WAIT
# (in the background: without the fix the waiter waits forever)
om rollback-wait "$T" >/dev/null 2>"$TEST_TMP/w.err" &
wpid=$!
if ! gone "$wpid"; then
	fail "the waiter is stuck on a pid-less lock"
	kill -9 "$wpid" 2>/dev/null  # it ignores TERM while rolling back
fi
is_orig "the waiter gave up on a pid-less lock"
[ -d "$R/lock" ] && fail "lock left behind"

# --- a live lock holder: the waiter keeps waiting, then rolls back
reset
om_rc 0 "apply (busy lock)" apply
T="$(tok)"
set_deadline "$(($(date +%s) - 1))"
mkdir "$R/lock"
echo "$TEST_PID" >"$R/lock/pid"
om rollback-wait "$T" >/dev/null 2>"$TEST_TMP/w.err" &
wpid=$!
sleep 3
kill -0 "$wpid" 2>/dev/null || fail "the waiter gave up on a busy lock: $(cat "$TEST_TMP/w.err")"
[ -f "$P" ] || fail "the waiter ignored the lock"
rm -rf "$R/lock"
gone "$wpid" || fail "the waiter did not finish after the lock was freed"
is_orig "the waiter did not roll back after the lock was freed"
unset OMESH_LOCK_WAIT

# --- the rollback needs no work dir (mktemp fails)
reset
om_rc 0 "apply (no mktemp)" apply
T="$(tok)"
set_deadline "$(($(date +%s) - 1))"
fake_cmd mktemp 1
om_rc 0 "waiter without mktemp" rollback-wait "$T"
rm -f "$TEST_BIN/mktemp"
is_orig "the waiter needs a work dir"

# --- SIGTERM during the rollback (procd stop, shutdown): it still finishes;
# the marker goes only after the services restarted
reset
om_rc 0 "apply (TERM)" apply
T="$(tok)"
set_deadline "$(($(date +%s) - 1))"
cat >"$TEST_ROOT/etc/init.d/network" <<'EOS'
#!/bin/sh
p=0
[ -f "$TEST_ROOT/etc/omesh/pending" ] && p=1
echo "/etc/init.d/network $* pending=$p" >>"$TEST_TMP/calls.log"
if [ "$1" = restart ] && [ -n "${KILL_PIDFILE:-}" ]; then
	pid="$(cat "$KILL_PIDFILE")"
	# never the test shell itself
	[ -n "$pid" ] && [ "$pid" != "$TEST_PID" ] && kill -TERM "$pid"
fi
exit 0
EOS
KILL_PIDFILE="$R/waiter.$T"
export KILL_PIDFILE
: >"$TEST_TMP/calls.log"
om_rc 0 "waiter gets TERM during the restart" rollback-wait "$T"
unset KILL_PIDFILE
fake_at "$TEST_ROOT/etc/init.d/network"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/network restart pending=1" "marker cleared before the restart"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/dnsmasq restart" "TERM stopped the rollback before dnsmasq"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/odhcpd restart" "TERM stopped the rollback before odhcpd"
[ -f "$P" ] && fail "marker left after a rollback that got TERM"
is_orig "rollback with TERM did not restore"

# --- token from the kernel's uuid
reset
mkdir -p "$TEST_ROOT/proc/sys/kernel/random"
echo "0123abcd-4567-89ef-0123-456789abcdef" >"$TEST_ROOT/proc/sys/kernel/random/uuid"
om_rc 0 "apply (uuid token)" apply
assert_eq "0123abcd456789ef0123456789abcdef" "$(tok)" "token from /proc/sys/kernel/random/uuid"
om_rc 0 "confirm" confirm
rm -rf "$TEST_ROOT/proc"
reset
om_rc 0 "apply (fallback token)" apply
case "$(tok)" in '' | *[!0-9a-f]*) fail "fallback token '$(tok)'" ;; esac
om_rc 0 "confirm" confirm

# --- work dirs of killed runs (unmasked *.raw dumps) are purged; others kept
mkdir -p "$R/work.999999999.abcdef" "$R/work.$TEST_PID.keep" "$R/other"
echo "option key 'secret'" >"$R/work.999999999.abcdef/wireless.0.raw"
om_rc 0 "check (purge)" check
[ -d "$R/work.999999999.abcdef" ] && fail "stale work dir of a dead pid kept"
[ -d "$R/work.$TEST_PID.keep" ] || fail "work dir of a live pid removed"
[ -d "$R/other" ] || fail "a dir that is not a work dir removed"
rm -rf "$R/work.$TEST_PID.keep" "$R/other"

# --- a refused apply does not truncate the pending apply's log
reset
om_rc 0 "apply (log)" apply
echo "MARK-OF-THE-PENDING-APPLY" >>"$R/last-apply.log"
om_rc 7 "second apply while pending" apply
assert_contains "$R/last-apply.log" "MARK-OF-THE-PENDING-APPLY" "the pending apply's log was truncated"
om_rc 0 "confirm" confirm
# ... nor does an apply refused for uncommitted changes or a bad config
echo "MARK-OF-THE-LAST-APPLY" >>"$R/last-apply.log"
uci set network.lan.hostname=x
om_rc 3 "apply with uncommitted changes" apply
uci revert network
assert_contains "$R/last-apply.log" "MARK-OF-THE-LAST-APPLY" "an apply refused for uncommitted changes truncated the log"
cp "$UCI_CONFIG_DIR/omesh" "$TEST_TMP/omesh.keep"
uci set omesh.main.role=bogus
uci commit omesh
om_rc 3 "apply with a bad role" apply
cp "$TEST_TMP/omesh.keep" "$UCI_CONFIG_DIR/omesh"
assert_contains "$R/last-apply.log" "MARK-OF-THE-LAST-APPLY" "an apply refused by check truncated the log"
# an apply that runs starts a new log
om_rc 0 "apply (new log)" apply --no-rollback
assert_not_contains "$R/last-apply.log" "MARK-OF-THE-LAST-APPLY" "a new apply kept the old log"
assert_contains "$R/last-apply.log" "apply: committed" "the new apply logs"

# --- replace_file's temp file is hidden from uci (dot-prefixed)
mkdir -p "$TEST_TMP/rf"
echo new >"$TEST_TMP/rf/src"
echo old >"$TEST_TMP/rf/network"
# shellcheck disable=SC2016  # expanded by the child shell
"$OMESH_SH" -c '
	. "$OMESH_LIB/common.sh"
	mv() { echo "mv $*" >>"$TEST_TMP/rf/mv.log"; command mv "$@"; }
	replace_file "$TEST_TMP/rf/src" "$TEST_TMP/rf/network"'
assert_contains "$TEST_TMP/rf/mv.log" "$TEST_TMP/rf/.network.omesh-tmp." "temp name dot-prefixed"
assert_eq new "$(cat "$TEST_TMP/rf/network")" "replace_file content"
true
