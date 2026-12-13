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
	*) head -n1 "$f" | grep -q '^#!/bin/sh' && echo "$f" ;;
	esac
done)"
if [ "$SC" != skip ]; then
	# shellcheck disable=SC2086
	"$SC" -s busybox -x -P SCRIPTDIR -P net/omesh/files/usr/lib/omesh $files
	echo "shellcheck: ok ($(echo "$files" | wc -l) files)"
fi
for sh in ${TEST_SHELLS:-dash sh}; do
	command -v "$sh" >/dev/null 2>&1 || continue
	echo "== tests with $sh"
	TEST_SHELL="$sh" tests/run.sh
done
