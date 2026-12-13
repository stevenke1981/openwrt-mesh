#!/bin/sh
# Build the omesh release package with the official OpenWrt SDK (Linux only).
#
#   scripts/build-sdk.sh 24.10.8|25.12.6 [target/subtarget]   (default x86/64)
#
# Downloads the SDK of that release from downloads.openwrt.org (file name taken
# from the release's sha256sums, checksum verified), extracts it into
# sdk/<version>-<target>-<subtarget>/, adds this repo's net/ dir as feed
# "omesh" (src-link), installs omesh and its dependencies from the feeds,
# builds it and copies the .ipk (24.10) or .apk (25.12) into out/<version>/.
# The package is arch independent (PKGARCH:=all), so any target's SDK works.
#
# SDK host requirements are the usual OpenWrt build prerequisites (make, gcc,
# perl, python3, git, rsync, unzip, zstd, file, wget or curl, ...).
# The sha256sums file itself is fetched over HTTPS but its GPG signature is not
# checked here.
set -eu

die() {
	echo "build-sdk: $*" >&2
	exit 1
}

[ "$(uname -s)" = Linux ] || die "the OpenWrt SDK runs only on Linux (this is $(uname -s)); use a Linux host, VM or CI (.github/workflows/ci.yml)."

[ $# -ge 1 ] && [ $# -le 2 ] || die "usage: $0 24.10.8|25.12.6 [target/subtarget]"
VERSION="$1"
TARGET="${2:-x86/64}"
case "$VERSION" in
24.10.8 | 25.12.6) ;;
*) die "unsupported release '$VERSION' (supported: 24.10.8, 25.12.6)" ;;
esac
case "$TARGET" in
*/*) ;;
*) die "target must look like target/subtarget, e.g. x86/64" ;;
esac
case "$TARGET" in
*[!a-z0-9_/-]* | */*/*) die "bad target '$TARGET'" ;;
esac

REPO="$(cd "$(dirname "$0")/.." && pwd)"
FEED_DIR="$REPO/net"
TDASH="$(echo "$TARGET" | tr / -)"
BASE="https://downloads.openwrt.org/releases/$VERSION/targets/$TARGET"
DL="$REPO/sdk/dl"
SDK="$REPO/sdk/$VERSION-$TDASH"
OUT="$REPO/out/$VERSION"

for t in make tar zstd sha256sum grep sed; do
	command -v "$t" >/dev/null 2>&1 || die "missing host tool: $t"
done
if command -v curl >/dev/null 2>&1; then
	fetch() { curl -fsSL -o "$2" "$1"; }
elif command -v wget >/dev/null 2>&1; then
	fetch() { wget -q -O "$2" "$1"; }
else
	die "need curl or wget"
fi

mkdir -p "$DL"
echo "== sha256sums for $VERSION $TARGET"
fetch "$BASE/sha256sums" "$DL/sha256sums.$VERSION-$TDASH"

# Line format: "<sha256> *openwrt-sdk-<ver>-<target>-<subtarget>_gcc-<x>_musl.Linux-x86_64.tar.zst"
VER_RE="$(echo "$VERSION" | sed 's/\./\\./g')"
LINE="$(grep -E "^[0-9a-f]{64} \*openwrt-sdk-$VER_RE-${TDASH}_gcc-[0-9.]+_musl\.Linux-x86_64\.tar\.zst\$" \
	"$DL/sha256sums.$VERSION-$TDASH" || true)"
[ -n "$LINE" ] || die "no SDK for $VERSION $TARGET in $BASE/sha256sums"
[ "$(echo "$LINE" | wc -l)" -eq 1 ] || die "several SDK files match in sha256sums"
SUM="${LINE%% *}"
FILE="${LINE#* \*}"

if [ -f "$DL/$FILE" ] && echo "$SUM  $DL/$FILE" | sha256sum -c - >/dev/null 2>&1; then
	echo "== $FILE already downloaded"
else
	echo "== downloading $FILE"
	fetch "$BASE/$FILE" "$DL/$FILE.part"
	mv "$DL/$FILE.part" "$DL/$FILE"
fi
echo "$SUM  $DL/$FILE" | sha256sum -c - || die "checksum mismatch for $FILE"

if [ ! -x "$SDK/scripts/feeds" ]; then
	echo "== extracting into $SDK"
	mkdir -p "$SDK"
	tar --zstd -xf "$DL/$FILE" --strip-components=1 -C "$SDK"
fi

cd "$SDK"
# Default feeds of the release plus this repo. Rewritten on every run.
grep -v '^src-link omesh ' feeds.conf.default >feeds.conf
echo "src-link omesh $FEED_DIR" >>feeds.conf

echo "== feeds"
./scripts/feeds update -a
# Installs omesh and, from the release feeds, what it depends on
# (kmod-batman-adv, batctl-default from the routing feed).
./scripts/feeds install omesh

echo "== build"
# The SDK's Config.in selects all packages by default (CONFIG_ALL=y).
make defconfig
make package/omesh/compile V=s

mkdir -p "$OUT"
rm -f "$OUT"/omesh_*.ipk "$OUT"/omesh-*.apk
find bin/packages -type f \( -name 'omesh_*.ipk' -o -name 'omesh-[0-9]*.apk' \) -exec cp {} "$OUT/" \;
found=""
for f in "$OUT"/omesh_*.ipk "$OUT"/omesh-*.apk; do
	[ -f "$f" ] && found="$found $f"
done
[ -n "$found" ] || die "no omesh package found under $SDK/bin/packages"
echo "== built:$found"
