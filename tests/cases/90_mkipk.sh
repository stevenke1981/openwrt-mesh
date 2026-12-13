# shellcheck shell=sh
# Packaging: scripts/mkipk.py (smoke-test .ipk) has the openwrt-24.10
# scripts/ipkg-build layout, fields and modes. Built from a fixture copy of the
# package with the expected final file list, so it does not depend on how far
# the core files are.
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
assert_rc 0 "mkipk builds the fixture" -- "$PYTHON" "$REPO/scripts/mkipk.py" --pkg-dir "$P" --out "$TEST_TMP/build"
IPK="$TEST_TMP/build/omesh_0.1.0-r1_all.ipk"
[ -f "$IPK" ] || fail "no $IPK"
cp "$IPK" "$TEST_TMP/first.ipk"
assert_rc 0 "mkipk rebuild" -- "$PYTHON" "$REPO/scripts/mkipk.py" --pkg-dir "$P" --out "$TEST_TMP/build"
cmp -s "$IPK" "$TEST_TMP/first.ipk" || fail "two builds with the same SOURCE_DATE_EPOCH differ"

out="$("$PYTHON" - "$IPK" "$P/Makefile" <<'PY'
import gzip, io, re, sys, tarfile

ipk, makefile = sys.argv[1], sys.argv[2]
bad = []
def check(cond, msg):
    if not cond:
        bad.append(msg)

raw = open(ipk, "rb").read()
check(raw[:2] == b"\x1f\x8b", "outer file is gzip")
check(raw[3] & 0x08 == 0, "gzip -n: no file name in header")

def members(blob):
    tf = tarfile.open(fileobj=io.BytesIO(gzip.decompress(blob)), mode="r:")
    out = []
    for ti in tf.getmembers():
        data = tf.extractfile(ti).read() if ti.isfile() else None
        out.append((ti, data))
    return out

def raw_names(blob):
    # member names straight from the headers (tarfile strips a dir's trailing /)
    t, out, off = gzip.decompress(blob), [], 0
    while off + 512 <= len(t) and t[off:off + 512] != bytes(512):
        h = t[off:off + 512]
        out.append(h[:100].split(b"\0")[0].decode())
        size = int(h[124:136].split(b"\0")[0].strip() or b"0", 8)
        off += 512 + (size + 511) // 512 * 512
    return out

def gnu(blob):
    # GNU format: ustar magic "ustar  \0" in the first header
    hdr = gzip.decompress(blob)[257:265]
    return hdr == b"ustar  \x00"

def owner_ok(ti):
    return ti.uid == 0 and ti.gid == 0 and ti.uname == "" and ti.gname == "" and ti.mtime == 1700000000

outer = members(raw)
check(gnu(raw), "outer tar is GNU format")
names = raw_names(raw)
check(names == ["./debian-binary", "./data.tar.gz", "./control.tar.gz"],
      "outer members in order, got %r" % names)
blobs = {ti.name: d for ti, d in outer}
for ti, _ in outer:
    check(owner_ok(ti), "outer %s owner 0/0, no names, fixed mtime" % ti.name)
check(blobs.get("./debian-binary") == b"2.0\n", "debian-binary is 2.0\\n")

data = members(blobs["./data.tar.gz"])
check(gnu(blobs["./data.tar.gz"]), "data tar is GNU format")
dnames = raw_names(blobs["./data.tar.gz"])
check(len(dnames) == len(data), "raw header count matches tarfile")
check(dnames[0] == "./", "data tar starts with ./")
check(all(n.startswith("./") for n in dnames), "all data paths start with ./")
check(dnames == sorted(dnames, key=lambda n: n.rstrip("/").split("/")), "data members sorted by name")
expect = {
    "./usr/sbin/omesh": 0o755, "./etc/init.d/omesh": 0o755, "./etc/config/omesh": 0o600,
    "./usr/lib/omesh/common.sh": 0o644, "./usr/lib/omesh/apply.sh": 0o644,
    "./lib/upgrade/keep.d/omesh": 0o644,
}
files = {ti.name: ti for ti, d in data if ti.isfile()}
check(sorted(files) == sorted(expect), "data files %r" % sorted(files))
for n, mode in expect.items():
    if n in files:
        check(files[n].mode == mode, "%s mode %04o, want %04o" % (n, files[n].mode, mode))
for ti, d in data:
    check(owner_ok(ti), "data %s owner 0/0, no names, fixed mtime" % ti.name)
    if ti.isdir():
        check(ti.mode == 0o755, "dir %s 0755" % ti.name)
for (ti, d), n in zip(data, dnames):
    check(n.endswith("/") == ti.isdir(), "raw name %s: trailing / exactly for directories" % n)
    if ti.isfile():
        check(d == ("# %s\n" % ti.name[2:]).encode(), "content of %s: %r" % (ti.name, d))
for d in ("./etc/", "./etc/config/", "./usr/lib/omesh/", "./lib/upgrade/keep.d/"):
    check(d in dnames, "data has directory %s" % d)

ctrl = members(blobs["./control.tar.gz"])
cnames = raw_names(blobs["./control.tar.gz"])
check(cnames == ["./", "./conffiles", "./control", "./postinst", "./prerm", "./prerm-pkg"],
      "control members %r" % cnames)
c = {"./" + ti.name.lstrip("./"): (ti, d) for ti, d in ctrl}
for n, mode in (("./control", 0o644), ("./conffiles", 0o644), ("./postinst", 0o755),
                ("./prerm", 0o755), ("./prerm-pkg", 0o755)):
    if n in c:
        check(c[n][0].mode == mode, "%s mode %04o" % (n, c[n][0].mode))
        check(owner_ok(c[n][0]), "control %s owner/mtime" % n)
check(c.get("./conffiles", (0, b""))[1] == b"/etc/config/omesh\n", "conffiles content")

control = c["./control"][1].decode()
fields = dict(re.findall(r"^([A-Za-z-]+): ?(.*)$", control, re.M))
check(fields.get("Package") == "omesh", "Package")
check(fields.get("Version") == "0.1.0-r1", "Version")
check(fields.get("Depends") == "libc, kmod-batman-adv, batctl-default", "Depends got %r" % fields.get("Depends"))
check(fields.get("Architecture") == "all", "Architecture all")
check(fields.get("License") == "GPL-2.0-only", "License")
check(fields.get("Section") == "net", "Section")
check(fields.get("SourceName") == "omesh", "SourceName")
check(fields.get("Source", "").startswith("feeds/"), "Source")
check(fields.get("Maintainer") == "omesh contributors", "Maintainer")
check(fields.get("SourceDateEpoch") == "1700000000", "SourceDateEpoch")
data_size = len(gzip.decompress(blobs["./data.tar.gz"]))
check(fields.get("Installed-Size") == str(data_size), "Installed-Size %r = uncompressed data tar %d" % (fields.get("Installed-Size"), data_size))
check(re.search(r"^Description:  \S", control, re.M), "Description first line")
check("wpad-mesh" in control, "Description mentions wpad-mesh")
check(all(l.startswith(" ") for l in control.split("Description:", 1)[1].splitlines()[1:]),
      "Description continuation lines start with a space")
check(control.endswith("\n") and "\r" not in control, "control LF only, ends with newline")

check(b"default_postinst $0 $@" in c["./postinst"][1], "postinst calls default_postinst")
check(b"default_prerm $0 $@" in c["./prerm"][1], "prerm calls default_prerm")
mk = open(makefile, "rb").read().decode()
body = re.search(r"^define Package/omesh/prerm\n(.*?)^endef$", mk, re.M | re.S).group(1)
check(c["./prerm-pkg"][1].decode() == body.replace("$$", "$"), "prerm-pkg is the Makefile prerm with $$ -> $")
check(b"${IPKG_INSTROOT}" in c["./prerm-pkg"][1], "prerm-pkg guarded by IPKG_INSTROOT")

for b in bad:
    print(b)
sys.exit(1 if bad else 0)
PY
)" || fail "ipk layout: $out"

# A required file missing must stop the build (install(1) would fail in the SDK).
rm "$P/files/etc/init.d/omesh"
assert_rc 1 "missing required file fails" -- "$PYTHON" "$REPO/scripts/mkipk.py" --pkg-dir "$P" --out "$TEST_TMP/build2"
assert_contains "$TEST_TMP/err" "files/etc/init.d/omesh" "error names the missing file"

# Once core has written every file, the real tree must build too.
F="$REPO/net/omesh/files"
if [ -f "$F/etc/config/omesh" ] && [ -f "$F/etc/init.d/omesh" ] && [ -f "$F/lib/upgrade/keep.d/omesh" ]; then
	assert_rc 0 "mkipk builds the real tree" -- "$PYTHON" "$REPO/scripts/mkipk.py" --out "$TEST_TMP/real"
fi
