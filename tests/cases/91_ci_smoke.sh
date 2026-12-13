# shellcheck shell=sh
# Packaging: the CI install smoke test's `plan` step (scripts/ci-smoke.sh)
# passes against the current core with the fake uci, laid out like the
# OpenWrt rootfs container: batman-adv only as a .ko file (not loaded), no
# Ethernet ports in /sys/class/net, no wpad. Keeps the CI expectations in step
# with the core's plan format.
omesh_env
rm -rf "$TEST_ROOT/sys/module/batman_adv" "$TEST_ROOT/sys/class/net"
mkdir -p "$TEST_ROOT/lib/modules/6.6.144"
: >"$TEST_ROOT/lib/modules/6.6.144/batman-adv.ko"
fake_wpa 1 1

# shellcheck disable=SC2086  # TEST_SHELL may be two words ("busybox sh")
OMESH_ROOT="$TEST_ROOT" OMESH="$OMESH_SH $OMESH" TMPDIR="$TEST_TMP" \
	${TEST_SHELL:-sh} "$REPO/scripts/ci-smoke.sh" plan >"$TEST_TMP/smoke.out" 2>&1 ||
	fail "ci-smoke.sh plan failed: $(cat "$TEST_TMP/smoke.out")"
assert_contains "$TEST_TMP/smoke.out" "ci-smoke: plan ok" "smoke plan reached the end"

# the check is not vacuous: without the batman-adv module plan must fail
rm "$TEST_ROOT/lib/modules/6.6.144/batman-adv.ko"
# shellcheck disable=SC2086
if OMESH_ROOT="$TEST_ROOT" OMESH="$OMESH_SH $OMESH" TMPDIR="$TEST_TMP" \
	${TEST_SHELL:-sh} "$REPO/scripts/ci-smoke.sh" plan >"$TEST_TMP/smoke2.out" 2>&1; then
	fail "ci-smoke.sh plan passed without batman-adv"
fi
assert_contains "$TEST_TMP/smoke2.out" "omesh plan exit 4 (expected 0)" "missing module reported"
