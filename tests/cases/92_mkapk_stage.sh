# shellcheck shell=sh
# Packaging: scripts/mkapk.sh --stage-only (scripts/apkstage.py) writes the
# .apk inputs the way openwrt-25.12 include/package-pack.mk does: apk mkpkg
# arguments, /lib/apk/packages/omesh.{list,conffiles,conffiles_static},
# post-install / post-upgrade / pre-deinstall. `apk mkpkg` itself needs Linux
# and apk-tools 3; it runs in CI (nosdk job).
P="$TEST_TMP/pkg"
mkdir -p "$P/files/usr/sbin" "$P/files/usr/lib/omesh" "$P/files/etc/config" \
	"$P/files/etc/init.d" "$P/files/lib/upgrade/keep.d"
cp "$REPO/net/omesh/Makefile" "$P/Makefile"
for f in usr/sbin/omesh usr/lib/omesh/common.sh usr/lib/omesh/apply.sh \
	etc/config/omesh etc/init.d/omesh lib/upgrade/keep.d/omesh; do
	printf '# %s\n' "$f" >"$P/files/$f"
done
SOURCE_DATE_EPOCH=1700000000
export SOURCE_DATE_EPOCH

assert_rc 0 "apkstage fixture, release 2" -- "$PYTHON" "$REPO/scripts/apkstage.py" \
	--pkg-dir "$P" --dir "$TEST_TMP/st" --out "$TEST_TMP/apkout" --release 2
assert_rc 1 "apkstage refuses a non-numeric release" -- "$PYTHON" "$REPO/scripts/apkstage.py" \
	--pkg-dir "$P" --dir "$TEST_TMP/bad" --release 2a
assert_rc 1 "apkstage refuses an existing dir" -- "$PYTHON" "$REPO/scripts/apkstage.py" \
	--pkg-dir "$P" --dir "$TEST_TMP/st"

out="$("$PYTHON" - "$TEST_TMP/st" "$P" <<'PY'
import hashlib, os, re, sys

st, pkg = sys.argv[1], sys.argv[2]
bad = []
def check(cond, msg):
    if not cond:
        bad.append(msg)
def rd(*p):
    with open(os.path.join(st, *p), "rb") as f:
        return f.read().decode()

args = rd("mkpkg.args").split("\n")[:-1]
check("\r" not in rd("mkpkg.args"), "mkpkg.args LF only")
pairs = list(zip(args[0::2], args[1::2]))
check(len(args) % 2 == 0, "args come in option/value pairs")
opts = [(o, v.split(":", 1)[0]) for o, v in pairs]
# order of the apk mkpkg call in openwrt-25.12 include/package-pack.mk
want = [("--info", "name"), ("--info", "version"), ("--info", "description"), ("--info", "arch"),
        ("--info", "license"), ("--info", "origin"), ("--info", "url"), ("--info", "maintainer"),
        ("--script", "post-install"), ("--script", "post-upgrade"), ("--script", "pre-deinstall"),
        ("--info", "depends"), ("--files", None), ("--output", None)]
check([(o, k if o in ("--info", "--script") else None) for o, k in opts] == want, "mkpkg options/order: %r" % opts)
info = {v.split(":", 1)[0]: v.split(":", 1)[1] for o, v in pairs if o == "--info"}
check(info.get("name") == "omesh", "name")
check(info.get("version") == "0.1.0-r2", "version with --release 2: %r" % info.get("version"))
check(info.get("arch") == "noarch", "arch noarch (PKGARCH:=all)")
check(info.get("license") == "GPL-2.0-only", "license")
check(info.get("maintainer") == "omesh contributors", "maintainer")
check(info.get("url") == "", "url empty (no PKG_URL)")
check(info.get("depends") == "libc kmod-batman-adv batctl-default", "depends %r" % info.get("depends"))
d = info.get("description", "")
check("wpad-mesh" in d and "  " not in d and d == d.strip(), "description is $(strip)ped, one line")
check(os.path.basename(dict(pairs)["--output"]) == "omesh-0.1.0-r2.apk", "output name omesh-<ver>.apk")

files = os.path.join(st, "files")
tree = []
for root, dirs, names in os.walk(files):
    for n in names:
        tree.append("/" + os.path.relpath(os.path.join(root, n), files).replace(os.sep, "/"))
meta = {"/lib/apk/packages/omesh.list", "/lib/apk/packages/omesh.conffiles", "/lib/apk/packages/omesh.conffiles_static"}
check(meta <= set(tree), "lib/apk/packages files present: %r" % sorted(tree))
installed = sorted((p for p in tree if p not in meta), key=lambda p: p.encode())
check(rd("files", "lib", "apk", "packages", "omesh.list") == "".join(p + "\n" for p in installed),
      "omesh.list = sorted installed files, without the lib/apk/packages files")
check(rd("files", "lib", "apk", "packages", "omesh.conffiles") == "/etc/config/omesh\n", "omesh.conffiles")
sha = hashlib.sha256(open(os.path.join(pkg, "files", "etc", "config", "omesh"), "rb").read()).hexdigest()
check(rd("files", "lib", "apk", "packages", "omesh.conffiles_static") == "/etc/config/omesh %s\n" % sha,
      "omesh.conffiles_static = path + sha256")
modes = dict(l.split(" ", 1)[::-1] for l in rd("modes").splitlines())
for p, m in (("/usr/sbin/omesh", "0755"), ("/etc/init.d/omesh", "0755"), ("/etc/config/omesh", "0600"),
             ("/usr/lib/omesh/common.sh", "0644"), ("/lib/upgrade/keep.d/omesh", "0644"),
             ("/lib/apk/packages/omesh.list", "0644"), ("/", "0755"), ("/lib/apk/packages", "0755")):
    check(modes.get(p) == m, "mode of %s: %r, want %s" % (p, modes.get(p), m))

head = '''#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="omesh"
add_group_and_user
default_postinst
'''
check(rd("scripts", "post-install") == head, "post-install as package-pack.mk writes it")
check(rd("scripts", "post-upgrade") == "#!/bin/sh\nexport PKG_UPGRADE=1\n" + head.split("\n", 1)[1],
      "post-upgrade = PKG_UPGRADE=1 + post-install without its shebang")
mk = open(os.path.join(pkg, "Makefile"), "rb").read().decode()
prerm = re.search(r"^define Package/omesh/prerm\n(.*?)^endef$", mk, re.M | re.S).group(1).replace("$$", "$")
prerm = "".join(l for l in prerm.splitlines(True) if not l.lstrip().startswith("#!"))
pre = '''#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="omesh"
default_prerm
''' + prerm
check(rd("scripts", "pre-deinstall") == pre, "pre-deinstall = default_prerm, then the Makefile prerm inlined")
check(rd("scripts", "pre-deinstall").count("#!") == 1, "pre-deinstall has one shebang")
check(rd("epoch") == "1700000000\n", "epoch from SOURCE_DATE_EPOCH")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
PY
)" || fail "apk staging: $out"

# mkapk.sh --stage-only wraps the same staging; --release is checked there too
# shellcheck disable=SC2086  # TEST_SHELL may be two words ("busybox sh")
assert_rc 0 "mkapk.sh --stage-only on the real tree" -- ${TEST_SHELL:-sh} "$REPO/scripts/mkapk.sh" \
	--release 3 --out "$TEST_TMP/apkout" --stage-only "$TEST_TMP/real"
assert_contains "$TEST_TMP/real/mkpkg.args" "version:0.1.0-r3" "mkapk.sh passes --release"
assert_contains "$TEST_TMP/real/files/lib/apk/packages/omesh.list" "/usr/lib/omesh/common.sh" "real tree listed"
# shellcheck disable=SC2086
assert_rc 1 "mkapk.sh refuses a bad release" -- ${TEST_SHELL:-sh} "$REPO/scripts/mkapk.sh" \
	--release x1 --stage-only "$TEST_TMP/real2"

# mkipk.py takes the same override
assert_rc 0 "mkipk --release 2" -- "$PYTHON" "$REPO/scripts/mkipk.py" --pkg-dir "$P" --out "$TEST_TMP/ipk" --release 2
[ -f "$TEST_TMP/ipk/omesh_0.1.0-r2_all.ipk" ] || fail "mkipk --release 2 did not write omesh_0.1.0-r2_all.ipk"
assert_rc 1 "mkipk refuses a bad release" -- "$PYTHON" "$REPO/scripts/mkipk.py" --pkg-dir "$P" --out "$TEST_TMP/ipk" --release r2
