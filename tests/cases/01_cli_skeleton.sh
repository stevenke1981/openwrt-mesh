# shellcheck shell=sh
setup_env
OMESH_LIB="$REPO/net/omesh/files/usr/lib/omesh"
export OMESH_LIB
OMESH="$REPO/net/omesh/files/usr/sbin/omesh"
assert_rc 0 "help" -- sh "$OMESH" help
assert_rc 2 "unknown command is a usage error" -- sh "$OMESH" bogus
