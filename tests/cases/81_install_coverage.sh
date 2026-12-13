# shellcheck shell=sh
# Packaging: every file under net/omesh/files/ is installed by a rule in the
# Makefile's install section (catches a new file that would never be packaged),
# with the mode the packaging contract asks for. The install section is read
# with scripts/mkipk.py's parser, which rejects any line form it does not know.

# coverage PKG_DIR: print "MODE /path" per file, or "UNCOVERED path"; also
# fail (rc 1) on uncovered files or a mode outside the contract.
coverage() {
	"$PYTHON" - "$REPO/scripts" "$1" <<'PY'
import fnmatch, os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import mkipk

pkg_dir = sys.argv[2]
meta = mkipk.parse_package(mkipk.read_makefile(os.path.join(pkg_dir, "Makefile")))
install = meta["install"]
rules = mkipk.parse_install(install)
n_lines = sum(1 for l in install.splitlines() if "$(INSTALL_" in l)
rc = 0
if n_lines != len(rules):
    print("PARSE %d install lines but %d rules" % (n_lines, len(rules)))
    rc = 1

def glob_match(pattern, rel):
    # shell glob: '*' does not cross '/', components must line up
    p, r = pattern.split("/"), rel.split("/")
    return len(p) == len(r) and all(fnmatch.fnmatchcase(b, a) for a, b in zip(p, r))

files_dir = os.path.join(pkg_dir, "files")
want = {"/usr/sbin/omesh": 0o755, "/etc/init.d/omesh": 0o755, "/etc/config/omesh": 0o600}
for root, dirs, names in os.walk(files_dir):
    dirs.sort()
    for n in sorted(names):
        rel = os.path.relpath(os.path.join(root, n), pkg_dir).replace(os.sep, "/")
        hits = [(mode, dest) for kind, mode, srcs, dest, opt in rules
                for s in srcs if glob_match(s[2:], rel)]
        if len(hits) != 1:
            print("UNCOVERED %s (%d rules)" % (rel, len(hits)))
            rc = 1
            continue
        mode, dest = hits[0]
        path = dest + n
        exp = want.get(path, 0o755 if path.startswith("/etc/uci-defaults/") else 0o644)
        if mode != exp:
            print("MODE %s is %04o, want %04o" % (path, mode, exp))
            rc = 1
        print("%04o %s" % (mode, path))
sys.exit(rc)
PY
}

# 1. the real tree (whatever core has written so far)
out="$(coverage "$REPO/net/omesh")" || fail "real files/ tree: $out"

# 2. the expected final file list (spec layout), in a fixture copy
P="$TEST_TMP/pkg"
mkdir -p "$P/files/usr/sbin" "$P/files/usr/lib/omesh" "$P/files/etc/config" \
	"$P/files/etc/init.d" "$P/files/lib/upgrade/keep.d" "$P/files/etc/uci-defaults"
cp "$REPO/net/omesh/Makefile" "$P/Makefile"
for f in usr/sbin/omesh usr/lib/omesh/common.sh usr/lib/omesh/apply.sh usr/lib/omesh/check.sh \
	etc/config/omesh etc/init.d/omesh lib/upgrade/keep.d/omesh etc/uci-defaults/90-omesh; do
	echo "# $f" >"$P/files/$f"
done
out="$(coverage "$P")" || fail "expected layout: $out"
echo "$out" >"$TEST_TMP/cov"
for line in "0755 /usr/sbin/omesh" "0644 /usr/lib/omesh/common.sh" "0644 /usr/lib/omesh/apply.sh" \
	"0600 /etc/config/omesh" "0755 /etc/init.d/omesh" "0644 /lib/upgrade/keep.d/omesh" \
	"0755 /etc/uci-defaults/90-omesh"; do
	assert_contains "$TEST_TMP/cov" "$line" "expected layout installs"
done

# 3. the check itself: a file no rule installs must be reported
mkdir -p "$P/files/usr/share/omesh"
echo x >"$P/files/usr/share/omesh/extra"
echo x >"$P/files/usr/lib/omesh/notes.txt"
if out="$(coverage "$P")"; then
	fail "uncovered files were not detected"
fi
echo "$out" >"$TEST_TMP/cov"
assert_contains "$TEST_TMP/cov" "UNCOVERED files/usr/share/omesh/extra" "detects file outside every rule"
assert_contains "$TEST_TMP/cov" "UNCOVERED files/usr/lib/omesh/notes.txt" "detects non-.sh file in lib dir"
