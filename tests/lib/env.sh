# shellcheck shell=sh
# Test environment helpers. Sourced by tests/run.sh before each case.
#
# setup_env creates a throw-away root under $TEST_TMP (made by run.sh with
# mktemp -d and removed after the case) and puts fakes first on PATH:
#   $TEST_ROOT/etc/config     UCI config dir used by the fake uci
#   $TEST_BIN                 fake executables (uci, and whatever a case adds)
# The code under test reads OMESH_ROOT as a prefix for every absolute path.

setup_env() {
	TEST_ROOT="$TEST_TMP/root"
	TEST_BIN="$TEST_TMP/bin"
	mkdir -p "$TEST_ROOT/etc/config" "$TEST_ROOT/tmp" "$TEST_BIN"
	UCI_CONFIG_DIR="$TEST_ROOT/etc/config"
	UCI_SAVE_DIR="$TEST_ROOT/tmp/.uci"
	FAKEUCI_LOG="$TEST_TMP/uci.log"
	OMESH_ROOT="$TEST_ROOT"
	export TEST_ROOT TEST_BIN UCI_CONFIG_DIR UCI_SAVE_DIR FAKEUCI_LOG OMESH_ROOT
	: >"$FAKEUCI_LOG"
	cat >"$TEST_BIN/uci" <<EOS
#!/bin/sh
exec "$PYTHON" "$REPO/tests/lib/fakeuci.py" "\$@"
EOS
	chmod +x "$TEST_BIN/uci"
	PATH="$TEST_BIN:$PATH"
	export PATH
}

# fake_cmd NAME [EXIT] [STDOUT]: an executable that logs its argv to
# $TEST_TMP/calls.log, prints STDOUT and exits with EXIT.
fake_cmd() {
	_name="$1"
	_rc="${2:-0}"
	_out="${3:-}"
	cat >"$TEST_BIN/$_name" <<EOS
#!/bin/sh
echo "$_name \$*" >>"$TEST_TMP/calls.log"
printf '%s' '$_out'
exit $_rc
EOS
	chmod +x "$TEST_BIN/$_name"
}

# write_config PKG: copy stdin to the UCI config file PKG.
write_config() {
	cat >"$UCI_CONFIG_DIR/$1"
}
