# shellcheck shell=sh
# Backups: monotonic names, pruning, integrity; a damaged pending marker.
omesh_env
fx_all
snapshot orig
exports orig
P="$TEST_ROOT/etc/omesh/pending"
B="$TEST_ROOT/etc/omesh/backup"
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"

tok() { sed -n 's/^token=//p' "$P"; }
pbk() { sed -n 's/^backup=//p' "$P"; }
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
# mkbk NAME: a complete backup of the original files
mkbk() {
	mkdir -p "$B/$1"
	: >"$B/$1/manifest"
	for _f in network wireless dhcp; do
		cp "$TEST_TMP/snap.orig/$_f" "$B/$1/$_f"
		printf '%s\t%s\n' "$_f" "$(wc -c <"$B/$1/$_f" | tr -d ' ')" >>"$B/$1/manifest"
	done
}

# --- M1: backups whose names sort after "now" (the clock went back: TZ,
# DST, NTP, date -s) must not cost the backup apply just made
mkdir -p "$B"
mkbk 29991231-235957
mkbk 29991231-235958
mkbk 29991231-235959
mkbk 000007-29991231T235959Z
mkbk 000008-29991231T235959Z
mkbk 000009-29991231T235959Z
printf '3\n' >"$TEST_ROOT/etc/omesh/backup.seq"
om_rc 0 "apply with future-named backups" apply
bk="$(pbk)"
[ -f "$B/$bk/manifest" ] || fail "the backup of this apply ($bk) was pruned"
case "$bk" in
000010-"$(date -u +%Y%m%d)"T[0-9][0-9][0-9][0-9][0-9][0-9]Z) ;;
*) fail "backup name: want 000010-<UTC stamp>, got $bk" ;;
esac
[ -d "$B/000007-29991231T235959Z" ] && fail "the oldest backup was not pruned"
[ -d "$B/000008-29991231T235959Z" ] || fail "a backup among the newest 3 was pruned"
grep -qx 10 "$TEST_ROOT/etc/omesh/backup.seq" || fail "sequence file not advanced"
assert_mode "$TEST_ROOT/etc/omesh/backup.seq" "-rw-------" "sequence file"
om_rc 0 "rollback after future-named backups" rollback
is_orig "rollback after future-named backups did not restore"

# --- M3: backup and marker are synced before the first uci change
reset
cat >"$TEST_BIN/sync" <<'EOS'
#!/bin/sh
p=0
[ -s "$TEST_ROOT/etc/omesh/pending" ] && p=1
n="$({ uci changes network; uci changes wireless; uci changes dhcp; } 2>/dev/null | wc -l | tr -d ' ')"
echo "sync pending=$p staged=$n" >>"$TEST_TMP/calls.log"
EOS
chmod +x "$TEST_BIN/sync"
: >"$TEST_TMP/calls.log"
om_rc 0 "apply (sync)" apply
assert_contains "$TEST_TMP/calls.log" "sync pending=1 staged=0" "sync after backup+marker, before staging"
: >"$TEST_TMP/calls.log"
om_rc 0 "rollback (sync)" rollback
assert_contains "$TEST_TMP/calls.log" "sync " "sync after a restore"
rm -f "$TEST_BIN/sync"

# --- M3: an empty marker (power cut before it reached flash) is not stale:
# the boot guard restores the newest complete backup
reset
om_rc 0 "apply (empty marker, boot)" apply
: >"$P"
om_rc 0 "boot guard with an empty marker" boot-guard
[ -f "$P" ] && fail "boot guard kept the empty marker"
is_orig "boot guard with an empty marker did not restore"
assert_contains "$TEST_TMP/err" "unreadable" "empty marker logged"

# ... and so does the waiter (garbage instead of an empty file)
reset
om_rc 0 "apply (empty marker, waiter)" apply
T="$(tok)"
printf 'garbage\n' >"$P"
om_rc 0 "waiter with an unreadable marker" rollback-wait "$T"
[ -f "$P" ] && fail "waiter kept the unreadable marker"
is_orig "waiter with an unreadable marker did not restore"

# --- M3: an empty file in the backup is not restored; the others are,
# the services restart, the marker stays
reset
om_rc 0 "apply (empty backup file)" apply
bk="$(pbk)"
: >"$B/$bk/network"
snapshot applied
: >"$TEST_TMP/calls.log"
om_rc 1 "rollback with an empty backup file" rollback
same_files "$TEST_TMP/snap.applied/network" "$UCI_CONFIG_DIR/network" "an empty backup file replaced network"
for f in wireless dhcp; do
	same_files "$TEST_TMP/snap.orig/$f" "$UCI_CONFIG_DIR/$f" "partial restore skipped $f"
done
assert_contains "$TEST_TMP/err" "network is empty or damaged" "empty backup file reported"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/network restart" "partial restore still restarts the network"
assert_contains "$TEST_TMP/calls.log" "/etc/init.d/dnsmasq restart" "partial restore still restarts dnsmasq"
[ -f "$P" ] || fail "marker dropped after a partial restore"
# the boot guard does the same
om_rc 0 "boot guard with an empty backup file" boot-guard
same_files "$TEST_TMP/snap.applied/network" "$UCI_CONFIG_DIR/network" "boot guard restored an empty file"
[ -f "$P" ] || fail "boot guard dropped the marker after a partial restore"

# --- a partial backup (a file of the manifest missing) is not "complete":
# with an unreadable marker the newest complete one is used
reset
om_rc 0 "apply A" apply
om_rc 0 "confirm A" confirm
fx_omesh node "radio1" "lan3" "option node_mgmt 'dhcp'"
om_rc 0 "apply B" apply
rm -f "$B/$(pbk)/wireless"
: >"$P"
om_rc 0 "boot guard, newest backup partial" boot-guard
is_orig "boot guard did not fall back to the newest complete backup"
fx_omesh node "radio1" "lan4" "option node_mgmt 'dhcp'"

# --- a failed backup leaves no partial dir, no marker, nothing changed
reset
realcp="$(command -v cp)"
cat >"$TEST_BIN/cp" <<EOS
#!/bin/sh
case "\$*" in */etc/omesh/backup/*/wireless*) exit 1 ;; esac
exec "$realcp" "\$@"
EOS
chmod +x "$TEST_BIN/cp"
om_rc 5 "apply with a failing backup" apply
rm -f "$TEST_BIN/cp"
assert_contains "$TEST_TMP/err" "could not create a backup" "backup failure message"
for d in "$B"/*; do
	[ -e "$d" ] && fail "partial backup left: $d"
done
[ -f "$P" ] && fail "marker left after a failed backup"
is_orig "a failed backup changed the config"
true
