# shellcheck shell=sh
# Tiny assertion helpers. Each failure prints a message and bumps FAILS;
# run.sh marks the case failed when FAILS > 0 at the end.

FAILS=0

fail() {
	printf "  FAIL: %s\n" "$*" >&2
	FAILS=$((FAILS + 1))
}

assert_eq() { # expected actual message
	[ "$1" = "$2" ] || fail "$3: expected [$1] got [$2]"
}

assert_rc() { # expected_rc message -- command...
	_exp="$1"
	_msg="$2"
	shift 3
	"$@" >"$TEST_TMP/out" 2>"$TEST_TMP/err"
	_rc=$?
	[ "$_rc" = "$_exp" ] || fail "$_msg: expected rc $_exp got $_rc; stderr: $(cat "$TEST_TMP/err")"
}

assert_contains() { # file pattern message (fixed string)
	grep -qF -- "$2" "$1" || fail "$3: [$2] not found in $1"
}

assert_not_contains() { # file pattern message (fixed string)
	if grep -qF -- "$2" "$1"; then fail "$3: [$2] unexpectedly found in $1"; fi
}

assert_uci() { # expected uci-path message
	_got="$(uci -q get "$2")" || _got="<unset>"
	[ "$1" = "$_got" ] || fail "$3: $2 expected [$1] got [$_got]"
}
