# shellcheck shell=sh
# Packaging: behaviour of the Makefile's prerm (Package/omesh/prerm).
# The script is taken from the Makefile ($$ -> $), its absolute paths are
# moved under $R, /usr/sbin/omesh is a fake that logs its arguments, and an
# `echo AFTER` is appended the way 25.12 appends default_prerm's caller text:
# the prerm must never exit early and must end with status 0.
R="$TEST_TMP/root"
mkdir -p "$R/etc/omesh/backup" "$R/usr/sbin"
"$PYTHON" - "$REPO/net/omesh/Makefile" "$TEST_TMP/prerm.sh" "$R" <<'PY' || fail "cannot extract prerm"
import re, sys
mk = open(sys.argv[1], "rb").read().decode()
body = re.search(r"^define Package/omesh/prerm\n(.*?)^endef$", mk, re.M | re.S).group(1)
body = body.replace("$$", "$")
root = sys.argv[3]
for p in ("/etc/omesh/", "/usr/sbin/omesh"):
    body = body.replace(p, root + p)
with open(sys.argv[2], "w", newline="\n") as f:
    f.write(body + "echo AFTER\n")
PY
cat >"$R/usr/sbin/omesh" <<'EOS'
#!/bin/sh
echo "omesh $*" >>"$CALLS"
exit "${FAKE_RC:-0}"
EOS
chmod +x "$R/usr/sbin/omesh"
CALLS="$TEST_TMP/calls.log"
export CALLS

# run_prerm: run it like opkg/apk would, output in $TEST_TMP/out and err
run_prerm() {
	: >"$CALLS"
	# TEST_SHELL may be two words ("busybox sh")
	# shellcheck disable=SC2086
	${TEST_SHELL:-sh} "$TEST_TMP/prerm.sh" >"$TEST_TMP/out" 2>"$TEST_TMP/err"
	echo $? >"$TEST_TMP/rc"
}
pending() { # TOKEN-LINE
	printf '%s\nbackup=20261213-120000\ndeadline=1\nop=apply\n' "$1" >"$R/etc/omesh/pending"
}

# 1. real removal with a pending apply: roll it back with the marker's token
pending "token=0123abcd4567ef89"
unset PKG_UPGRADE IPKG_INSTROOT FAKE_RC
run_prerm
assert_eq "omesh rollback --if-pending 0123abcd4567ef89" "$(cat "$CALLS")" "pending: rollback with token"
assert_contains "$TEST_TMP/out" "was never confirmed" "pending: loud message"
assert_contains "$TEST_TMP/out" "the unconfirmed change was rolled back" "pending: success message"
assert_contains "$TEST_TMP/out" "AFTER" "pending: no early exit (25.12 inlining)"
assert_eq 0 "$(cat "$TEST_TMP/rc")" "pending: status 0"

# 2. the rollback fails: say how to recover, still no exit and status 0
FAKE_RC=5
export FAKE_RC
run_prerm
assert_contains "$TEST_TMP/err" "ROLLBACK FAILED" "rollback failure reported"
assert_contains "$TEST_TMP/err" "/etc/omesh/backup/" "recovery names the backup dir"
assert_contains "$TEST_TMP/out" "AFTER" "failure: no early exit"
assert_eq 0 "$(cat "$TEST_TMP/rc")" "failure: status 0"
unset FAKE_RC

# 3. marker without a token: no rollback call, recovery text
pending "garbage=1"
run_prerm
assert_eq "" "$(cat "$CALLS")" "no token: omesh not called"
assert_contains "$TEST_TMP/err" "ROLLBACK FAILED" "no token: recovery text"

# 4. upgrade (PKG_UPGRADE=1) and image build (IPKG_INSTROOT set): silent, no call
pending "token=0123abcd4567ef89"
PKG_UPGRADE=1
export PKG_UPGRADE
run_prerm
assert_eq "" "$(cat "$CALLS")" "upgrade: omesh not called"
assert_eq "AFTER" "$(cat "$TEST_TMP/out")" "upgrade: silent"
unset PKG_UPGRADE
IPKG_INSTROOT="$TEST_TMP/img"
export IPKG_INSTROOT
run_prerm
assert_eq "" "$(cat "$CALLS")" "image build: omesh not called"
assert_eq "AFTER" "$(cat "$TEST_TMP/out")" "image build: silent"
unset IPKG_INSTROOT

# 5. nothing pending: no call; with a state file only the hint
rm "$R/etc/omesh/pending"
run_prerm
assert_eq "" "$(cat "$CALLS")" "not pending: omesh not called"
assert_eq "AFTER" "$(cat "$TEST_TMP/out")" "no state: silent"
: >"$R/etc/omesh/state"
run_prerm
assert_eq "" "$(cat "$CALLS")" "state only: omesh not called"
assert_contains "$TEST_TMP/out" "run 'omesh remove' before removing the package" "state: hint"
assert_eq 0 "$(cat "$TEST_TMP/rc")" "state: status 0"
