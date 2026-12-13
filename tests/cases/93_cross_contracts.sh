# shellcheck shell=sh
# Contracts between packages that no single package's tests see.
INIT="$REPO/net/omesh/files/etc/init.d/omesh"
start="$(sed -n 's/^START=//p' "$INIT")"
case "$start" in
'' | *[!0-9]*) fail "init script has no numeric START" ;;
esac
# The container install test must check the rc.d link the init script really
# creates, not a hard-coded number that goes stale when START changes.
if grep -n 'S[0-9][0-9]omesh' "$REPO/scripts/test-install.sh" >"$TEST_TMP/hits"; then
	fail "scripts/test-install.sh hard-codes an rc.d start number: $(cat "$TEST_TMP/hits")"
fi
grep -q 'START=' "$REPO/scripts/test-install.sh" ||
	fail "scripts/test-install.sh should read START from /etc/init.d/omesh"

# docs/configuration.md shows the shipped /etc/config/omesh verbatim (from the
# `config mesh` line on); it must not drift from the real file.
CONF="$REPO/net/omesh/files/etc/config/omesh"
sed -n '/^config mesh/,$p' "$CONF" >"$TEST_TMP/shipped"
awk '/^## 2\./ { s = 1 } s && /^```$/ { n++; next } s && n == 1 { print } n >= 2 { exit }' \
	"$REPO/docs/configuration.md" >"$TEST_TMP/documented"
if ! cmp -s "$TEST_TMP/shipped" "$TEST_TMP/documented"; then
	fail "docs/configuration.md section 2 differs from $CONF: $(diff "$TEST_TMP/shipped" "$TEST_TMP/documented" | head -n 6 | tr '\n' '|')"
fi
