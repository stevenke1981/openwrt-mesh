# shellcheck shell=sh
# The SAE key survives exactly and never leaks.
omesh_env
fx_all
fx_omesh gateway "radio0 radio1" "lan4"

# printable keys with quotes, spaces, $, backslash, '
K1="a'b \"c\" \$HOME \\x y'"
K2=" lead\\\\ \`id\` \$(x) ;|&<>*?[] trail "

for K in "$K1" "$K2"; do
	uci set "omesh.main.key=$K"
	uci commit omesh
	[ "$(uci get omesh.main.key)" = "$K" ] || fail "fixture: key not stored exactly"
	: >"$TEST_TMP/calls.log"

	om_rc 0 "check" check
	cp "$TEST_TMP/out" "$TEST_TMP/check.out"
	om_rc 0 "plan" plan
	cat "$TEST_TMP/check.out" "$TEST_TMP/err" >>"$TEST_TMP/out"
	KE="$(printf '%s' "$K" | sed "s/'/'\\\\''/g")"
	assert_not_contains "$TEST_TMP/out" "$K" "key in check/plan output"
	assert_not_contains "$TEST_TMP/out" "$KE" "quoted key in check/plan output"
	assert_contains "$TEST_TMP/out" "uci set wireless.omesh_radio0.key='***'" "plan masks the key"

	om_rc 0 "apply" apply
	cp "$TEST_TMP/out" "$TEST_TMP/apply.out"
	cp "$TEST_TMP/err" "$TEST_TMP/apply.err"
	om_rc 0 "confirm" confirm
	for r in radio0 radio1; do
		[ "$(uci get "wireless.omesh_$r.key")" = "$K" ] || fail "key of $r not exact: [$(uci get "wireless.omesh_$r.key")]"
	done
	# the AP keys are untouched
	assert_uci apsecret-0 wireless.default_radio0.key "AP key kept"

	for f in "$TEST_TMP/apply.out" "$TEST_TMP/apply.err" "$TEST_TMP/out" "$TEST_TMP/err" "$TEST_TMP/calls.log"; do
		assert_not_contains "$f" "$K" "key in $(basename "$f")"
		assert_not_contains "$f" "$KE" "quoted key in $(basename "$f")"
	done
	# files: only /etc/config/wireless, /etc/config/omesh and backups
	# raw, and as uci writes it to a file (' as '\'', $KE)
	{
		grep -rlF -- "$K" "$TEST_ROOT"
		grep -rlF -- "$KE" "$TEST_ROOT"
	} | sed "s|^$TEST_ROOT||" | sort -u >"$TEST_TMP/hits"
	grep -v -e '^/etc/config/wireless$' -e '^/etc/config/omesh$' -e '^/etc/omesh/backup/[0-9-]*/wireless$' \
		"$TEST_TMP/hits" >"$TEST_TMP/badhits"
	[ -s "$TEST_TMP/badhits" ] && fail "key found in: $(tr '\n' ' ' <"$TEST_TMP/badhits")"
	grep -q '^/etc/config/wireless$' "$TEST_TMP/hits" || fail "key not in wireless (grep self-check)"
done
# a backup of the configured state holds the key; it must be private
grep -lF -- "$(printf '%s' "$K1" | sed "s/'/'\\\\''/g")" "$TEST_ROOT"/etc/omesh/backup/*/wireless >/dev/null ||
	fail "expected the first key in a backup"
if modes_supported; then
	for f in "$TEST_ROOT"/etc/omesh/backup/*/wireless; do
		[ "$(file_mode "$f")" = "-rw-------" ] || fail "backup $f is not mode 600"
	done
	[ "$(file_mode "$TEST_ROOT/etc/omesh")" = "drwx------" ] || fail "/etc/omesh is not 700"
else
	echo "  note: this filesystem ignores chmod; file modes not checked" >&2
fi
# other user strings with quotes and backslashes are shown and stored exactly
M="m'e\\sh \"x\""
uci set "omesh.main.mesh_id=$M" && uci commit omesh
om_rc 0 "plan with an odd mesh_id" plan
assert_contains "$TEST_TMP/out" "uci set wireless.omesh_radio0.mesh_id='m'\\''e\\sh \"x\"'" "mesh_id shown exactly"
om_rc 0 "apply odd mesh_id" apply --no-rollback
[ "$(uci get wireless.omesh_radio0.mesh_id)" = "$M" ] || fail "mesh_id not stored exactly"

# never through `uci batch` (no quoting of user strings there)
assert_not_contains "$FAKEUCI_LOG" "batch" "uci batch used"
# the key reached uci only as the value of `uci set ...key=` arguments
grep -F -- "$K2" "$FAKEUCI_LOG" | grep -v '^set wireless\.omesh_radio[01]\.key=' | grep -v '^set omesh\.main\.key=' >"$TEST_TMP/argv" 
[ -s "$TEST_TMP/argv" ] && fail "key in other uci argv: $(cat "$TEST_TMP/argv")"
true
