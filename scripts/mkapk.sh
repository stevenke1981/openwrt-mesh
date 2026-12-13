#!/bin/sh
# Build omesh-<version>-r<N>.apk (OpenWrt 25.12, apk-tools 3) WITHOUT the SDK.
# A cross-check of the packaging only: release packages come from the SDK
# (scripts/build-sdk.sh, the `sdk` CI job).
#
#   scripts/mkapk.sh [--release N] [--out DIR]       build DIR/omesh-<ver>-rN.apk
#   scripts/mkapk.sh [--release N] --stage-only DIR  only write the inputs to DIR
#
# scripts/apkstage.py stages the files, /lib/apk/packages/omesh.{list,
# conffiles,conffiles_static}, the post-install, post-upgrade and pre-deinstall
# scripts and the `apk mkpkg` arguments as openwrt-25.12 include/package-pack.mk
# makes them, from net/omesh/Makefile (the same parser as scripts/mkipk.py).
# Then this script runs `apk mkpkg` as root or under fakeroot (it records file
# owners) and reads the package back with `apk adbdump`.
#
# Building needs Linux, apk-tools 3 as $APK or `apk` on PATH
# (scripts/get-apk-tools.sh builds the version OpenWrt 25.12 uses) and python3.
# --stage-only runs anywhere python3 runs. SOURCE_DATE_EPOCH: as mkipk.py.
set -eu

die() {
	echo "mkapk: $*" >&2
	exit 1
}

REPO="$(cd "$(dirname "$0")/.." && pwd)"
release=""
out="$REPO/out"
stage_only=""
while [ $# -gt 0 ]; do
	case "$1" in
	--release) [ $# -ge 2 ] || die "--release needs a number"; release="$2"; shift 2 ;;
	--out) [ $# -ge 2 ] || die "--out needs a dir"; out="$2"; shift 2 ;;
	--stage-only) [ $# -ge 2 ] || die "--stage-only needs a dir"; stage_only="$2"; shift 2 ;;
	*) die "usage: $0 [--release N] [--out DIR] [--stage-only DIR]" ;;
	esac
done
case "$release" in
'' | *[!0-9]*) [ -z "$release" ] || die "--release must be digits, got '$release'" ;;
esac

PY="${PYTHON:-python3}"
command -v "$PY" >/dev/null 2>&1 || PY=python
stage() { # DIR
	if [ -n "$release" ]; then
		"$PY" "$REPO/scripts/apkstage.py" --dir "$1" --out "$out" --release "$release"
	else
		"$PY" "$REPO/scripts/apkstage.py" --dir "$1" --out "$out"
	fi
}

if [ -n "$stage_only" ]; then
	stage "$stage_only" >/dev/null
	echo "mkapk: staged into $stage_only (no package built)"
	exit 0
fi

[ "$(uname -s)" = Linux ] || die "building the .apk needs Linux (use --stage-only elsewhere)"
APK="${APK:-$(command -v apk || true)}"
[ -n "$APK" ] || die "apk-tools 3 not found: set APK or put apk on PATH (scripts/get-apk-tools.sh)"
apk_version="$("$APK" --version 2>&1 | head -n 1)" || die "cannot run $APK"
case "$apk_version" in
"apk-tools 3."*) ;;
*) die "need apk-tools 3.x, $APK says: $apk_version" ;;
esac
asroot=""
if [ "$(id -u)" != 0 ]; then
	command -v fakeroot >/dev/null 2>&1 || die "apk mkpkg records file owners: run as root or install fakeroot"
	asroot=fakeroot
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/omesh-apk.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
file="$(stage "$work/s")"

# the modes apkstage.py set must be what the file system now has
while read -r mode path; do
	got="$(stat -c %a "$work/s/files$path")"
	[ "$(printf '%04o' "0$got")" = "$mode" ] || die "$path has mode $got, want $mode"
done <"$work/s/modes"

SOURCE_DATE_EPOCH="$(cat "$work/s/epoch")"
export SOURCE_DATE_EPOCH
set --
while IFS= read -r a; do
	set -- "$@" "$a"
done <"$work/s/mkpkg.args"
rm -f "$file"
echo "mkapk: $APK ($apk_version)${asroot:+ under fakeroot}"
$asroot "$APK" mkpkg "$@" || die "apk mkpkg failed"

# Read it back, so that a broken package fails here and not on a router.
dump="$("$APK" adbdump "$file")" || die "apk adbdump cannot read $file"
for want in "name: omesh" "arch: noarch" "license: GPL-2.0-only" \
	kmod-batman-adv batctl-default omesh.conffiles_static omesh.list; do
	printf '%s\n' "$dump" | grep -qF -- "$want" || {
		printf '%s\n' "$dump" >&2
		die "no '$want' in the metadata of $file (dump above)"
	}
done
ver="$(sed -n 's/^--info$//;s/^version://p' "$work/s/mkpkg.args")"
printf '%s\n' "$dump" | grep -qF "version: $ver" || die "no 'version: $ver' in $file"
echo "mkapk: built $file ($(wc -c <"$file" | tr -d ' ') bytes; cross-check only, not a release package)"
