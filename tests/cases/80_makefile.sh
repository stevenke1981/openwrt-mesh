# shellcheck shell=sh
# Packaging: net/omesh/Makefile sanity (variables, version grammar, conffiles,
# prerm). The checks run in Python so the Makefile is parsed the same way on
# every host shell.
MK="$REPO/net/omesh/Makefile"
[ -f "$MK" ] || fail "missing $MK"

out="$("$PYTHON" - "$MK" <<'PY'
import re, sys

text = open(sys.argv[1], "rb").read().decode("utf-8")
bad = []
def check(cond, msg):
    if not cond:
        bad.append(msg)

def var(src, name):
    m = re.search(r"^[ \t]*%s[ \t]*:=[ \t]*(.*?)[ \t]*$" % re.escape(name), src, re.M)
    return m.group(1) if m else None

def define(name):
    m = re.search(r"^define %s[ \t]*\n(.*?)^endef[ \t]*$" % re.escape(name), text, re.M | re.S)
    return m.group(1) if m else None

# apk-tools v3.0.5 src/version.c apk_version_validate():
# digit{.digit}...{letter}{_suf{#}}...{~hash}{-r#}
APK_VER = re.compile(r"[0-9]+(\.[0-9]+)*[a-z]?(_(alpha|beta|pre|rc|cvs|svn|git|hg|p)[0-9]*)*(~[0-9a-f]+)?(-r[0-9]+)?")
def apk_version_ok(v):
    return APK_VER.fullmatch(v) is not None
# self-test of the checker
for good in ("0.1.0", "0.1.0-r1", "1.2.3a", "1.0_beta1", "1.0_rc2_p1", "2024.3-r13", "1.0~abc12-r2"):
    check(apk_version_ok(good), "checker rejects valid version %s" % good)
for badv in ("0.1.0-beta", "v0.1.0", "0.1.0-1", "1..2", "1.0_foo", "1.0-r", "1.a.2", "", "0.1.0 ", "1.0-r1-r2"):
    check(not apk_version_ok(badv), "checker accepts invalid version %r" % badv)

check("include $(TOPDIR)/rules.mk" in text, "include $(TOPDIR)/rules.mk")
check("include $(INCLUDE_DIR)/package.mk" in text, "include $(INCLUDE_DIR)/package.mk")
check(re.search(r"^\$\(eval \$\(call BuildPackage,omesh\)\)$", text, re.M), "eval BuildPackage,omesh")
check(var(text, "PKG_NAME") == "omesh", "PKG_NAME omesh")
ver, rel = var(text, "PKG_VERSION"), var(text, "PKG_RELEASE")
check(ver == "0.1.0", "PKG_VERSION 0.1.0 (got %r)" % ver)
check(rel is not None and re.fullmatch(r"[0-9]+", rel), "PKG_RELEASE integer (got %r)" % rel)
check(ver is not None and apk_version_ok(ver), "PKG_VERSION %r fits apk version grammar" % ver)
check(ver is not None and rel is not None and apk_version_ok("%s-r%s" % (ver, rel)),
      "VERSION %s-r%s fits apk version grammar" % (ver, rel))
check(var(text, "PKG_LICENSE") == "GPL-2.0-only", "PKG_LICENSE GPL-2.0-only")
mt = var(text, "PKG_MAINTAINER")
check(mt and "@" not in mt and "<" not in mt, "PKG_MAINTAINER set, no e-mail (got %r)" % mt)

pkg = define("Package/omesh") or ""
check(var(pkg, "SECTION") == "net", "SECTION net")
check(var(pkg, "CATEGORY") == "Network", "CATEGORY Network")
check(var(pkg, "TITLE"), "TITLE set")
check(var(pkg, "PKGARCH") == "all", "PKGARCH all")
check(var(pkg, "DEPENDS") == "+kmod-batman-adv +batctl-default",
      "DEPENDS exactly +kmod-batman-adv +batctl-default (got %r)" % var(pkg, "DEPENDS"))
desc = define("Package/omesh/description") or ""
check("wpad-mesh" in desc, "description mentions wpad-mesh")
check(define("Build/Compile") is not None and define("Build/Compile").strip() == "", "Build/Compile empty")

conf = define("Package/omesh/conffiles")
check(conf is not None and conf.split() == ["/etc/config/omesh"],
      "conffiles is exactly /etc/config/omesh (got %r)" % conf)

for s in ("postinst", "preinst", "postrm"):
    check(define("Package/omesh/%s" % s) is None, "no %s script (contract: no custom network changes)" % s)
prerm = define("Package/omesh/prerm")
check(prerm is not None, "prerm defined")
if prerm is not None:
    lines = prerm.splitlines()
    check(lines and lines[0] == "#!/bin/sh", "prerm starts with #!/bin/sh")
    # 25.12 inlines prerm after default_prerm: an exit would end pre-deinstall.
    check(not re.search(r"\bexit\b", prerm), "prerm has no exit")
    # Contract: everything sits under one guard (live system, real removal).
    body = [l for l in lines[1:] if l.strip()]
    check(body and body[0] == 'if [ -z "$${IPKG_INSTROOT}" ] && [ "$${PKG_UPGRADE}" != "1" ]; then'
          and body[-1] == "fi", "whole prerm guarded by IPKG_INSTROOT and PKG_UPGRADE")
    # The only command that may change anything: rolling back a pending apply
    # with the token of the pending marker, and only when the marker exists.
    code = [l.strip() for l in lines if not l.lstrip().startswith("echo ")]
    calls = [l for l in code if "/usr/sbin/omesh" in l]
    check(len(calls) == 1 and 'rollback --if-pending "$${omesh_token}"' in calls[0],
          "exactly one omesh call, rollback --if-pending TOKEN (got %r)" % calls)
    check('[ -f /etc/omesh/pending ]' in prerm, "rollback only when /etc/omesh/pending exists")
    check("sed -n 's/^token=//p' /etc/omesh/pending" in prerm, "token read from the token= line")
    check(re.search(r"ROLLBACK FAILED.*\n.*/etc/omesh/backup/", prerm), "failure prints how to recover")
    joined = "\n".join(code)
    for word in ("uci", "wifi", "reload_config", "batctl", "ubus", "rm", "mv", "cp", "restart",
                 "/etc/init.d", "remove", "apply", "confirm"):
        check(not re.search(r"(?<![\w/.-])%s(?![\w-])" % re.escape(word), joined),
              "prerm code must not run %r" % word)

for b in bad:
    print(b)
sys.exit(1 if bad else 0)
PY
)" || fail "Makefile sanity: $out"
