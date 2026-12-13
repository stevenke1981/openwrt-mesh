#!/bin/sh
# Build apk-tools 3.0.5 from source (the version OpenWrt 25.12 builds its
# packages with) and print the path of its `apk` binary; nothing else goes to
# standard output:
#
#   APK="$(scripts/get-apk-tools.sh [DIR])"
#
# DIR keeps the source and the build (default: sdk/apk-tools-3.0.5 in this
# repo, git-ignored); a second run reuses it. Linux only, written for Ubuntu:
# missing build tools are installed with apt-get (through sudo unless root),
# fakeroot too, because scripts/mkapk.sh needs it.
#
# Source: Alpine's GitHub mirror, because gitlab.alpinelinux.org answers
# GitHub's runners with HTTP 418. The tag is checked against the commit that
# openwrt-25.12 package/system/apk/Makefile pins (PKG_SOURCE_VERSION).
# Adapted from github.com/stevenke1981/openwrtctl packaging/openwrt/get-apk-tools.sh.
set -eu

version=3.0.5
commit=b5a31c0d865342ad80be10d68f1bb3d3ad9b0866
repo=https://github.com/alpinelinux/apk-tools.git
min_meson=0.64

log() { echo "get-apk-tools.sh: $*" >&2; }
die() {
	log "$*"
	exit 1
}

[ "$(uname -s)" = Linux ] || die "Linux only (this is $(uname -s))"

REPO="$(cd "$(dirname "$0")/.." && pwd)"
dir="${1:-$REPO/sdk/apk-tools-$version}"
apk="$dir/build/src/apk"

if [ -x "$apk" ] && "$apk" --version 2>/dev/null | grep -q "^apk-tools $version,"; then
	log "using $apk built before"
	echo "$apk"
	exit 0
fi

meson_ok() {
	v="$(meson --version 2>/dev/null)" || return 1
	[ "$(printf '%s\n%s\n' "$min_meson" "$v" | sort -V | head -n 1)" = "$min_meson" ]
}

missing=""
command -v git >/dev/null 2>&1 || missing="$missing git"
command -v cc >/dev/null 2>&1 || missing="$missing gcc"
command -v pkg-config >/dev/null 2>&1 || missing="$missing pkg-config"
command -v ninja >/dev/null 2>&1 || missing="$missing ninja-build"
command -v fakeroot >/dev/null 2>&1 || missing="$missing fakeroot"
meson_ok || missing="$missing meson"
if command -v pkg-config >/dev/null 2>&1; then
	pkg-config --exists openssl || missing="$missing libssl-dev"
	pkg-config --exists zlib || missing="$missing zlib1g-dev"
else
	missing="$missing libssl-dev zlib1g-dev"
fi
if [ -n "$missing" ]; then
	command -v apt-get >/dev/null 2>&1 || die "install these (Debian names):$missing"
	sudo=""
	[ "$(id -u)" = 0 ] || sudo=sudo
	log "installing$missing"
	$sudo apt-get update -qq >&2
	# env, because sudo does not pass the caller's environment on
	# shellcheck disable=SC2086  # word lists on purpose
	$sudo env DEBIAN_FRONTEND=noninteractive \
		apt-get install -y -qq --no-install-recommends $missing >&2
fi
meson=meson
if ! meson_ok; then
	# older Ubuntu releases ship an older meson: take one from PyPI, in DIR
	log "meson >= $min_meson needed, installing it from PyPI into $dir/venv"
	python3 -m venv "$dir/venv" >&2
	"$dir/venv/bin/pip" install --quiet 'meson>=1.3,<2' >&2
	meson="$dir/venv/bin/meson"
fi

rm -rf "$dir/src" "$dir/build"
mkdir -p "$dir"
log "fetching apk-tools v$version from $repo"
git clone --quiet --depth 1 --branch "v$version" "$repo" "$dir/src" >&2
got="$(git -C "$dir/src" rev-parse HEAD)"
[ "$got" = "$commit" ] || die "tag v$version is commit $got, expected $commit"

# OpenWrt's host build options (MESON_HOST_ARGS of package/system/apk/Makefile)
# without -Db_lto and without the help text (which needs lua), as in the
# reference project above; not checked whether `apk mkpkg` output differs.
log "building apk-tools v$version"
VERSION="$version" "$meson" setup "$dir/build" "$dir/src" \
	-Ddocs=disabled \
	-Dhelp=disabled \
	-Dlua=disabled \
	-Ddefault_library=static \
	-Durl_backend=wget \
	-Dzstd=disabled \
	-Dpython=disabled \
	-Dtests=disabled \
	-Dcrypto_backend=openssl >&2
ninja -C "$dir/build" src/apk >&2

"$apk" --version | grep -q "^apk-tools $version," || die "$apk does not report version $version"
log "built $("$apk" --version)"
echo "$apk"
