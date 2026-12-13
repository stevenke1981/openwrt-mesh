#!/bin/sh
# Lint + host tests. Usage: scripts/check.sh
# SHELLCHECK may point at a shellcheck binary; it is required (set
# SHELLCHECK=skip to run tests only, which CI never does).
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
SC="${SHELLCHECK:-shellcheck}"
files="$(find net scripts tests -type f ! -name '*.py' | sort | while read -r f; do
	case "$f" in
	*.sh) echo "$f" ;;
	*) if head -n1 "$f" | grep -q '^#!/bin/sh'; then echo "$f"; fi ;;
	esac
done)"
if [ "$SC" != skip ]; then
	# shellcheck disable=SC2086
	"$SC" -s busybox -x -P SCRIPTDIR -P net/omesh/files/usr/lib/omesh $files
	echo "shellcheck: ok ($(echo "$files" | wc -l) files)"
fi
# TEST_SHELLS: space-separated names; "busybox-ash" means `busybox sh` (OpenWrt's shell).
# A listed shell that is missing is an error, except in the default list.
for sh in ${TEST_SHELLS:-dash sh}; do
	cmd="$sh"
	[ "$sh" = busybox-ash ] && cmd="busybox sh"
	if ! command -v "${cmd%% *}" >/dev/null 2>&1; then
		[ -z "${TEST_SHELLS:-}" ] && continue
		echo "check: shell not found: $sh" >&2
		exit 1
	fi
	echo "== tests with $sh"
	TEST_SHELL="$cmd" tests/run.sh
done
