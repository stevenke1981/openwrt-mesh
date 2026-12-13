#!/bin/sh
# Install, upgrade, use and remove the omesh package inside an OpenWrt root
# file system container (docker.io/openwrt/rootfs), e.g.
#
#   docker run --rm -v "$PWD:/w" -w /w openwrt/rootfs:x86-64-24.10.8 \
#     sh scripts/test-install.sh out/omesh_0.1.0-r1_all.ipk out/omesh_0.1.0-r2_all.ipk
#   docker run --rm -v "$PWD:/w" -w /w openwrt/rootfs:x86-64-25.12.6 \
#     sh scripts/test-install.sh out/omesh-0.1.0-r1.apk out/omesh-0.1.0-r2.apk
#
# OLD and NEW are the same files packaged with two release numbers (NEW
# higher). The root file system's package manager decides the format: opkg
# (.ipk, 24.10) or apk (.apk, 25.12). The dependencies (kmod-batman-adv,
# batctl-default) come from the release's package feeds: needs network.
#
# Steps: install OLD (files, modes, conffile registration, init script
# enabled); change /etc/config/omesh; upgrade to NEW (the change stays);
# sysupgrade -l keeps the changed conffile; scripts/ci-smoke.sh plan;
# `omesh apply` for real (uci commit, pending rollback); remove the package:
# the prerm must roll the unconfirmed apply back. There is no "skip": a check
# that cannot run fails the script.
#
# It installs and removes packages: it runs only in a container (/.dockerenv),
# unless OMESH_TEST_HERE=1. BusyBox ash, POSIX sh. Exits at the first failure.
# Adapted from github.com/stevenke1981/openwrtctl packaging/openwrt/test-install.sh.
set -eu

name=omesh
bin=/usr/sbin/omesh
conf=/etc/config/omesh
marker="# changed by test-install.sh"
here="$(cd "$(dirname "$0")" && pwd)"

step() { echo "==> $*"; }
ok() { echo "    ok: $*"; }
fail() {
	echo "FAILED: $*" >&2
	exit 1
}

[ $# -eq 2 ] || fail "usage: test-install.sh OLD_PACKAGE NEW_PACKAGE"
[ -f /.dockerenv ] || [ "${OMESH_TEST_HERE:-0}" = 1 ] ||
	fail "not in a container; set OMESH_TEST_HERE=1 to run it here anyway"
old="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
new="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
[ -f "$old" ] || fail "not found: $1"
[ -f "$new" ] || fail "not found: $2"
[ -f "$here/ci-smoke.sh" ] || fail "not found: $here/ci-smoke.sh"

# the container has no /var/lock (openwrt/docker README); opkg needs it
mkdir -p /var/lock
if command -v apk >/dev/null 2>&1; then
	pm=apk
elif command -v opkg >/dev/null 2>&1; then
	pm=opkg
else
	fail "neither apk nor opkg found: is this an OpenWrt root file system?"
fi
case "$pm:$old:$new" in
apk:*.apk:*.apk | opkg:*.ipk:*.ipk) ;;
*) fail "wrong package format for $pm (apk: .apk, opkg: .ipk): $old $new" ;;
esac

# shellcheck source=/dev/null  # the container's release file
. /etc/openwrt_release
echo "OpenWrt $DISTRIB_RELEASE ($DISTRIB_ARCH), package manager: $pm"

installed_version() {
	if [ $pm = apk ]; then
		apk list --installed --manifest "$name" 2>/dev/null | awk -v n="$name" '$1 == n { print $2 }'
	else
		opkg list-installed "$name" 2>/dev/null | awk -v n="$name" '$1 == n { print $3 }'
	fi
}
install_pkg() {
	if [ $pm = apk ]; then
		apk add --allow-untrusted "$1"
	else
		opkg install "$1"
	fi
}
remove_pkg() {
	if [ $pm = apk ]; then apk del "$name"; else opkg remove "$name"; fi
}
# mode_is PATH LS_MODE (e.g. -rwxr-xr-x): busybox ls, no stat needed
mode_is() {
	# shellcheck disable=SC2012  # fixed paths; busybox may lack stat
	m="$(ls -ld "$1" | awk '{ print $1 }')"
	[ "$m" = "$2" ] || fail "$1 has mode $m, want $2"
}

check_installed() {
	version="$(installed_version)"
	[ -n "$version" ] || fail "$pm does not list $name as installed"
	ok "$pm lists $name $version"
	mode_is $bin -rwxr-xr-x
	mode_is /etc/init.d/omesh -rwxr-xr-x
	mode_is $conf -rw-------
	mode_is /lib/upgrade/keep.d/omesh -rw-r--r--
	n=0
	for f in /usr/lib/omesh/*.sh; do
		mode_is "$f" -rw-r--r--
		n=$((n + 1))
	done
	[ "$n" -ge 2 ] || fail "only $n files in /usr/lib/omesh"
	grep -qx /etc/omesh/ /lib/upgrade/keep.d/omesh || fail "keep.d/omesh does not list /etc/omesh/"
	ok "files and modes ($n lib modules)"
	if [ $pm = apk ]; then
		grep -qx "$conf" /lib/apk/packages/$name.conffiles || fail "$conf not in /lib/apk/packages/$name.conffiles"
		grep -q "^$conf [0-9a-f]\{64\}\$" /lib/apk/packages/$name.conffiles_static ||
			fail "$conf not in /lib/apk/packages/$name.conffiles_static"
		grep -qx $bin /lib/apk/packages/$name.list || fail "$bin not in /lib/apk/packages/$name.list"
		ok "$conf is a conffile (/lib/apk/packages/$name.conffiles*)"
	else
		awk -v n="$name" '/^Package:/ { p = $2 } p == n && /^ \// { print $1 }' /usr/lib/opkg/status |
			grep -qx "$conf" || fail "$conf is not a conffile in /usr/lib/opkg/status"
		ok "$conf is a conffile (/usr/lib/opkg/status)"
	fi
	omesh_start="$(sed -n 's/^START=//p' /etc/init.d/omesh)"
	[ -n "$omesh_start" ] || fail "/etc/init.d/omesh has no START="
	ls "/etc/rc.d/S${omesh_start}omesh" >/dev/null 2>&1 ||
		fail "/etc/rc.d/S${omesh_start}omesh missing: default_postinst did not enable the init script"
	ok "init script enabled (S${omesh_start})"
	$bin help >/dev/null || fail "$bin help failed"
	ok "$bin help"
}

[ -z "$(installed_version)" ] || fail "$name is already installed"

step "$pm update (dependencies come from the release feeds)"
if [ $pm = apk ]; then apk update; else opkg update; fi

step "install $(basename "$old")"
# exit codes are printed, not judged: the postinst scripts of omesh and of
# the kmod dependency start services / load modules, which a container cannot
# do; what must hold is checked right after
rc=0
install_pkg "$old" || rc=$?
echo "    $pm exit $rc"
check_installed
old_version="$version"

step "change $conf, then upgrade to $(basename "$new")"
echo "$marker" >>$conf
rc=0
install_pkg "$new" || rc=$?
echo "    $pm exit $rc"
check_installed
[ "$version" != "$old_version" ] || fail "version is still $old_version after the upgrade"
grep -qxF "$marker" $conf || fail "the upgrade replaced the changed $conf"
ok "the changed $conf was kept"
for f in $conf-opkg $conf.apk-new; do
	[ ! -e "$f" ] || echo "    note: the new default is in $f"
done

step "sysupgrade -l (files a sysupgrade backup keeps)"
list="$(sysupgrade -l)" || fail "sysupgrade -l does not run here"
printf '%s\n' "$list" | grep -qx "$conf" || fail "sysupgrade -l does not list the changed $conf"
ok "sysupgrade -l lists $conf"

step "omesh plan with the real uci (scripts/ci-smoke.sh plan)"
sh "$here/ci-smoke.sh" plan

step "omesh apply (real uci commit, rollback pending)"
$bin apply --no-reload --rollback-timeout 3600 || fail "omesh apply exit $?"
[ "$(uci -q get wireless.omesh_radio0.mode)" = mesh ] || fail "wireless.omesh_radio0.mode is not committed"
[ "$(uci -q get network.bat0.proto)" = batadv ] || fail "network.bat0.proto is not committed"
grep -q '^token=' /etc/omesh/pending || fail "no pending marker after apply"
ok "applied; /etc/omesh/pending: $(grep '^token=' /etc/omesh/pending)"
list="$(sysupgrade -l)" || fail "sysupgrade -l does not run here"
printf '%s\n' "$list" | grep -qx /etc/omesh/state || fail "sysupgrade -l does not keep /etc/omesh/state (keep.d)"
ok "sysupgrade -l keeps /etc/omesh/state"

step "remove $name: the prerm must roll the unconfirmed apply back"
rc=0
remove_pkg >/tmp/remove.out 2>&1 || rc=$?
cat /tmp/remove.out
echo "    $pm exit $rc"
grep -qF "was never confirmed" /tmp/remove.out || fail "prerm did not report the pending apply"
grep -qF "the unconfirmed change was rolled back" /tmp/remove.out || fail "prerm did not roll back"
[ ! -e /etc/omesh/pending ] || fail "/etc/omesh/pending is still there"
if uci -q get wireless.omesh_radio0 >/dev/null; then
	fail "wireless.omesh_radio0 is still in /etc/config/wireless"
fi
if uci -q get network.bat0 >/dev/null; then
	fail "network.bat0 is still in /etc/config/network"
fi
ok "the unconfirmed apply was rolled back"
[ -z "$(installed_version)" ] || fail "$pm still lists $name"
[ ! -e $bin ] || fail "$bin is still there"
ok "$bin is gone"
[ ! -e $conf ] || echo "    note: $conf stays ($pm keeps changed configuration files)"

echo "PASSED: $name on OpenWrt $DISTRIB_RELEASE with $pm"
