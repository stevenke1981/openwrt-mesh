#!/bin/sh
# Host-side test runner. Usage: tests/run.sh [case-file...]
# Runs each tests/cases/*.sh in its own shell ($TEST_SHELL, default sh;
# use TEST_SHELL=dash or TEST_SHELL='busybox sh' for POSIX strictness) with a fresh temp dir.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
export REPO
TEST_SHELL="${TEST_SHELL:-sh}"
if [ -z "${PYTHON:-}" ]; then
	for p in python3 python; do
		if "$p" -c 'import sys; sys.exit(sys.version_info < (3, 6))' 2>/dev/null; then
			PYTHON="$p"
			break
		fi
	done
fi
[ -n "${PYTHON:-}" ] || { echo "python3 not found" >&2; exit 2; }
export PYTHON

[ $# -gt 0 ] || set -- "$REPO"/tests/cases/*.sh
pass=0
failed=""
for case in "$@"; do
	TEST_TMP="$(mktemp -d)"
	export TEST_TMP
	# shellcheck disable=SC2016  # expanded by the child shell
	# TEST_SHELL may carry arguments (e.g. "busybox sh"), so it is split on purpose.
	# shellcheck disable=SC2086
	if $TEST_SHELL -c '. "$REPO/tests/lib/assert.sh"; . "$REPO/tests/lib/env.sh"; . "$1"; [ "$FAILS" -eq 0 ]' case "$case"; then
		pass=$((pass + 1))
		echo "ok   $(basename "$case")"
	else
		failed="$failed $(basename "$case")"
		echo "FAIL $(basename "$case")"
	fi
	rm -rf "$TEST_TMP"
done
echo "passed: $pass  failed:${failed:- none}"
[ -z "$failed" ]
