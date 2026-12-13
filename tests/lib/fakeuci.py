#!/usr/bin/env python3
"""Minimal fake of OpenWrt's `uci` CLI for host-side tests.

Not a full reimplementation. It supports what omesh uses:
  uci [-q] [-n] [-N] [-X] [-c confdir] [-P savedir] get|set|add|add_list|
      del_list|delete|rename|show|export|commit|revert|changes|batch|import
Config files live in confdir (default $UCI_CONFIG_DIR or /etc/config).
Uncommitted changes live as JSON in savedir (default $UCI_SAVE_DIR or
confdir/../.uci-staged) until `commit`.

Behaviour copied from uci at the commits pinned by OpenWrt 24.10
(16ff0bad) and 25.12 (66127cd7); cli.c, list.c and file.c are identical
in both:
  - anonymous section names are "cfg%02x%04x" % (n_section, djbhash(type)
    & 0xffff), computed when the section is created (list.c
    uci_fixup_section), so they are stable across invocations;
  - `show` prints anonymous sections as @type[idx] unless -X is given;
    values are always single-quoted ('\\'' for a quote);
  - `get` prints list elements separated by " ", quoting only elements
    that contain whitespace (cli.c uci_show_value);
  - `export` prints "package X" then "\\nconfig type ['name']" per section
    and a final "\\n"; anonymous names only with -n (file.c
    uci_export_package); a committed file is the same without the header;
  - `changes` prints the saved delta ("pkg.sec.opt='v'", "+=", "-=",
    "-pkg.sec") (cli.c uci_show_changes);
  - package commands with more than one config argument exit 255;
  - `set x.y.z=` deletes an existing option and is a no-op otherwise;
    `del_list` on a plain option is a no-op; `delete` of a missing entry
    fails with "Entry not found".

Every invocation is appended to $FAKEUCI_LOG when that is set, so tests can
assert which commands ran. If $FAKEUCI_FAIL_ON is set to a shell glob and
the space-joined arguments match it, the command fails (exit 1) without
doing anything: tests use this to break apply at a chosen step.
"""

import fnmatch
import json
import os
import re
import shlex
import sys

QUIET = False
EXPORT_NAMES = False
SHOW_EXT = True


class UciError(Exception):
    pass


class UsageError(Exception):
    pass


# ---------------------------------------------------------------- parsing

def _tokens(line):
    lex = shlex.shlex(line, posix=True)
    lex.whitespace_split = True
    lex.commenters = "#"
    return list(lex)


def djbhash(h, s):
    if h == 0xFFFFFFFF:
        h = 5381
    for ch in s.encode("utf-8"):
        h = ((h << 5) + h + ch) & 0xFFFFFFFF
    return h & 0x7FFFFFFF


def anon_name(n_section, stype):
    return "cfg%02x%04x" % (n_section & 0xFF, djbhash(0xFFFFFFFF, stype) % (1 << 16))


def parse_config(text):
    """Return {sections: [{name, type, anon, options}], n: n_section}."""
    sections = []
    cur = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        tok = _tokens(line)
        if not tok:
            continue
        kw = tok[0]
        if kw == "package":
            continue
        if kw == "config":
            stype = tok[1]
            n = len(sections) + 1
            if len(tok) > 2 and tok[2] != "":
                cur = {"name": tok[2], "type": stype, "anon": False, "options": {}}
            else:
                cur = {"name": anon_name(n, stype), "type": stype, "anon": True, "options": {}}
            sections.append(cur)
        elif kw == "option":
            if cur is None:
                raise UciError("option outside section")
            cur["options"][tok[1]] = tok[2] if len(tok) > 2 else ""
        elif kw == "list":
            if cur is None:
                raise UciError("list outside section")
            val = tok[2] if len(tok) > 2 else ""
            existing = cur["options"].get(tok[1])
            if not isinstance(existing, list):
                existing = []
            existing.append(val)
            cur["options"][tok[1]] = existing
        else:
            raise UciError("parse error: %s" % raw)
    return {"sections": sections, "n": len(sections)}


def _q(val):
    return "'" + val.replace("'", "'\\''") + "'"


def dump_config(sections, names=False):
    """Body of `uci export` / a committed file (file.c uci_export_package)."""
    out = []
    for s in sections:
        head = "\nconfig %s" % s["type"]
        if not s["anon"] or names:
            head += " %s" % _q(s["name"])
        out.append(head + "\n")
        for k, v in s["options"].items():
            if isinstance(v, list):
                for item in v:
                    out.append("\tlist %s %s\n" % (k, _q(item)))
            else:
                out.append("\toption %s %s\n" % (k, _q(v)))
    out.append("\n")
    return "".join(out)


# ---------------------------------------------------------------- storage

class Store:
    def __init__(self, confdir, savedir):
        self.confdir = confdir
        self.savedir = savedir
        self.cache = {}

    def _staged_path(self, pkg):
        return os.path.join(self.savedir, pkg + ".json")

    def _conf_path(self, pkg):
        return os.path.join(self.confdir, pkg)

    def load(self, pkg, create=False):
        if pkg in self.cache:
            return self.cache[pkg]
        if not pkg or not re.match(r"^[A-Za-z0-9_-]+$", pkg):
            raise UciError("Invalid argument")
        sp = self._staged_path(pkg)
        cp = self._conf_path(pkg)
        if os.path.exists(sp):
            with open(sp, encoding="utf-8") as f:
                data = json.load(f)
        elif os.path.exists(cp):
            with open(cp, encoding="utf-8") as f:
                data = parse_config(f.read())
            data["delta"] = []
        elif create:
            data = {"sections": [], "n": 0, "delta": []}
        else:
            raise UciError("Entry not found")
        self.cache[pkg] = data
        return data

    def sections(self, pkg, create=False):
        return self.load(pkg, create)["sections"]

    def delta(self, pkg, line):
        self.cache[pkg]["delta"].append(line)

    def stage(self, pkg):
        os.makedirs(self.savedir, exist_ok=True)
        with open(self._staged_path(pkg), "w", encoding="utf-8") as f:
            json.dump(self.cache[pkg], f)

    def commit(self, pkg):
        sp = self._staged_path(pkg)
        if not os.path.exists(sp):
            return
        data = self.load(pkg)
        os.makedirs(self.confdir, exist_ok=True)
        with open(self._conf_path(pkg), "w", encoding="utf-8", newline="\n") as f:
            f.write(dump_config(data["sections"]))
        os.remove(sp)

    def revert(self, pkg):
        sp = self._staged_path(pkg)
        if os.path.exists(sp):
            os.remove(sp)
        self.cache.pop(pkg, None)

    def staged_pkgs(self):
        if not os.path.isdir(self.savedir):
            return []
        return sorted(f[:-5] for f in os.listdir(self.savedir) if f.endswith(".json"))

    def all_pkgs(self):
        names = set(self.staged_pkgs())
        if os.path.isdir(self.confdir):
            names |= {f for f in os.listdir(self.confdir)
                      if not f.startswith(".") and os.path.isfile(self._conf_path(f))}
        return sorted(names)


# ---------------------------------------------------------------- addressing

def find_section(sections, ref):
    m = re.match(r"^@([A-Za-z0-9_-]+)\[(-?\d+)\]$", ref or "")
    if m:
        typ, idx = m.group(1), int(m.group(2))
        matches = [s for s in sections if s["type"] == typ]
        try:
            return matches[idx]
        except IndexError:
            return None
    for s in sections:
        if s["name"] == ref:
            return s
    return None


def split_path(path):
    """pkg[.section[.option]][=value] -> (pkg, sec, opt, value|None)."""
    if path is None:
        raise UsageError()
    value = None
    if "=" in path:
        path, value = path.split("=", 1)
    parts = path.split(".")
    if len(parts) > 3 or not parts[0]:
        raise UciError("Invalid argument")
    while len(parts) < 3:
        parts.append(None)
    return parts[0], parts[1], parts[2], value


def ext_ref(sections, s):
    """Name as `uci show` prints it (cli.c uci_lookup_section_ref)."""
    if not s["anon"] or not SHOW_EXT:
        return s["name"]
    same = [x for x in sections if x["type"] == s["type"]]
    return "@%s[%d]" % (s["type"], same.index(s))


# ---------------------------------------------------------------- commands

def get_value(v):
    if not isinstance(v, list):
        return v
    out = []
    for item in v:
        out.append(_q(item) if re.search(r"[ \t\r\n]", item) else item)
    return " ".join(out)


def cmd_get(store, arg):
    pkg, sec, opt, _ = split_path(arg)
    sections = store.sections(pkg)
    s = find_section(sections, sec) if sec else None
    if s is None:
        raise UciError("Entry not found")
    if opt is None:
        print(s["type"])
        return
    if opt not in s["options"]:
        raise UciError("Entry not found")
    print(get_value(s["options"][opt]))


def cmd_set(store, arg):
    pkg, sec, opt, value = split_path(arg)
    if value is None or sec is None:
        raise UciError("Invalid argument")
    sections = store.sections(pkg, create=True)
    s = find_section(sections, sec)
    if value == "":
        # list.c uci_set: an empty value deletes, a missing entry is no error
        if s is None or (opt is not None and opt not in s["options"]):
            return
        return cmd_delete(store, "%s.%s%s" % (pkg, s["name"], "" if opt is None else "." + opt))
    if opt is None:
        if s is None:
            if sec.startswith("@") or not re.match(r"^[A-Za-z0-9_]+$", sec):
                raise UciError("Invalid argument")
            sections.append({"name": sec, "type": value, "anon": False, "options": {}})
            store.load(pkg)["n"] += 1
        else:
            s["type"] = value
            sec = s["name"]
    else:
        if s is None:
            raise UciError("Entry not found")
        if not re.match(r"^[A-Za-z0-9_]+$", opt):
            raise UciError("Invalid argument")
        s["options"][opt] = value
        sec = s["name"]
    store.delta(pkg, "%s.%s%s=%s" % (pkg, sec, "" if opt is None else "." + opt, _q(value)))
    store.stage(pkg)


def cmd_add(store, pkg, typ):
    # real uci fails on a missing package; kept permissive (00_fakeuci.sh)
    data = store.load(pkg, create=True)
    data["n"] += 1
    name = anon_name(data["n"], typ)
    data["sections"].append({"name": name, "type": typ, "anon": True, "options": {}})
    store.delta(pkg, "%s.%s=%s" % (pkg, name, _q(typ)))
    store.stage(pkg)
    print(name)


def cmd_add_list(store, arg):
    pkg, sec, opt, value = split_path(arg)
    if value is None or opt is None:
        raise UciError("Invalid argument")
    s = find_section(store.sections(pkg), sec)
    if s is None:
        raise UciError("Entry not found")
    cur = s["options"].get(opt)
    if cur is None:
        cur = []
    elif not isinstance(cur, list):
        cur = [cur]
    cur.append(value)
    s["options"][opt] = cur
    store.delta(pkg, "%s.%s.%s+=%s" % (pkg, s["name"], opt, _q(value)))
    store.stage(pkg)


def cmd_del_list(store, arg):
    pkg, sec, opt, value = split_path(arg)
    if value is None or opt is None:
        raise UciError("Invalid argument")
    s = find_section(store.sections(pkg), sec)
    if s is None:
        raise UciError("Entry not found")
    cur = s["options"].get(opt)
    if not isinstance(cur, list):
        return  # list.c uci_del_list: not a list -> nothing, no error
    s["options"][opt] = [v for v in cur if v != value]
    if not s["options"][opt]:
        del s["options"][opt]
    store.delta(pkg, "%s.%s.%s-=%s" % (pkg, s["name"], opt, _q(value)))
    store.stage(pkg)


def cmd_delete(store, arg):
    pkg, sec, opt, value = split_path(arg)
    sections = store.sections(pkg)
    s = find_section(sections, sec)
    if s is None:
        raise UciError("Entry not found")
    if opt is None:
        sections.remove(s)
    else:
        if opt not in s["options"]:
            raise UciError("Entry not found")
        if value is not None and isinstance(s["options"][opt], list):
            idx = int(value)
            lst = s["options"][opt]
            if 0 <= idx < len(lst):
                del lst[idx]
            if not lst:
                del s["options"][opt]
        else:
            del s["options"][opt]
    store.delta(pkg, "-%s.%s%s" % (pkg, s["name"], "" if opt is None else "." + opt))
    store.stage(pkg)


def cmd_rename(store, arg):
    pkg, sec, opt, value = split_path(arg)
    if value is None:
        raise UciError("Invalid argument")
    s = find_section(store.sections(pkg), sec)
    if s is None:
        raise UciError("Entry not found")
    old = s["name"]
    if opt is None:
        s["name"] = value
        s["anon"] = False
    else:
        s["options"][value] = s["options"].pop(opt)
    store.delta(pkg, "@%s.%s%s=%s" % (pkg, old, "" if opt is None else "." + opt, _q(value)))
    store.stage(pkg)


def show_value(v):
    return " ".join(_q(i) for i in v) if isinstance(v, list) else _q(v)


def show_lines(store, pkg, sec_ref=None):
    sections = store.sections(pkg)
    out = []
    for s in sections:
        if sec_ref and s is not find_section(sections, sec_ref):
            continue
        label = ext_ref(sections, s) if not sec_ref else s["name"]
        out.append("%s.%s=%s" % (pkg, label, s["type"]))
        for k, v in s["options"].items():
            out.append("%s.%s.%s=%s" % (pkg, label, k, show_value(v)))
    return out


def cmd_show(store, arg):
    if arg is None:
        for p in store.all_pkgs():
            lines = show_lines(store, p)
            if lines:
                print("\n".join(lines))
        return
    pkg, sec, opt, _ = split_path(arg)
    if opt is not None:
        s = find_section(store.sections(pkg), sec)
        if s is None or opt not in s["options"]:
            raise UciError("Entry not found")
        print("%s.%s.%s=%s" % (pkg, s["name"], opt, show_value(s["options"][opt])))
        return
    if sec is not None and find_section(store.sections(pkg), sec) is None:
        raise UciError("Entry not found")
    lines = show_lines(store, pkg, sec)
    if lines:
        print("\n".join(lines))


def cmd_export(store, pkg):
    sections = store.sections(pkg)
    sys.stdout.write("package %s\n" % pkg)
    sys.stdout.write(dump_config(sections, names=EXPORT_NAMES))


def cmd_import(store, pkg, text):
    data = parse_config(text)
    data["delta"] = []
    store.cache[pkg] = data
    store.stage(pkg)


def cmd_commit(store, pkg):
    for p in ([pkg] if pkg else store.staged_pkgs()):
        store.load(p)  # "Entry not found" for an unknown config, like uci
        store.commit(p)


def cmd_revert(store, arg):
    pkg = split_path(arg)[0]
    store.revert(pkg)


def cmd_changes(store, pkg):
    for p in ([pkg] if pkg else store.staged_pkgs()):
        data = store.load(p)
        for line in data.get("delta", []):
            print(line)


PACKAGE_CMDS = ("show", "export", "commit", "changes")


def run(store, argv, stdin_text=None):
    if not argv:
        raise UsageError()
    cmd, rest = argv[0], argv[1:]
    if cmd in PACKAGE_CMDS and len(rest) > 1:
        raise UsageError()  # cli.c uci_do_package_cmd: argc > 2 -> 255
    a1 = rest[0] if rest else None
    if cmd == "get":
        cmd_get(store, a1)
    elif cmd == "set":
        cmd_set(store, a1)
    elif cmd == "add":
        if len(rest) != 2:
            raise UsageError()
        cmd_add(store, rest[0], rest[1])
    elif cmd == "add_list":
        cmd_add_list(store, a1)
    elif cmd == "del_list":
        cmd_del_list(store, a1)
    elif cmd in ("delete", "del"):
        cmd_delete(store, a1)
    elif cmd in ("rename", "ren"):
        cmd_rename(store, a1)
    elif cmd == "show":
        cmd_show(store, a1)
    elif cmd == "export":
        if a1 is None:
            for p in store.all_pkgs():
                cmd_export(store, p)
        else:
            cmd_export(store, a1)
    elif cmd == "import":
        cmd_import(store, a1, stdin_text if stdin_text is not None else sys.stdin.read())
    elif cmd == "commit":
        cmd_commit(store, a1)
    elif cmd == "revert":
        cmd_revert(store, a1)
    elif cmd == "changes":
        cmd_changes(store, a1)
    elif cmd == "batch":
        text = stdin_text if stdin_text is not None else sys.stdin.read()
        for line in text.splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line == "commit":
                cmd_commit(store, None)
                continue
            run(store, _tokens(line))
    else:
        raise UsageError()


def main():
    global QUIET, EXPORT_NAMES, SHOW_EXT
    # Always LF, also on Windows hosts, like the real uci.
    sys.stdout.reconfigure(newline="\n")
    sys.stderr.reconfigure(newline="\n")
    args = sys.argv[1:]
    confdir = os.environ.get("UCI_CONFIG_DIR", "/etc/config")
    savedir = os.environ.get("UCI_SAVE_DIR")
    while args and args[0].startswith("-") and len(args[0]) == 2:
        flag = args.pop(0)
        if flag == "-q":
            QUIET = True
        elif flag == "-n":
            EXPORT_NAMES = True
        elif flag == "-N":
            EXPORT_NAMES = False
        elif flag == "-X":
            SHOW_EXT = False
        elif flag == "-c":
            confdir = args.pop(0)
        elif flag == "-P" or flag == "-p":
            savedir = args.pop(0)
        elif flag == "-S":
            pass
        else:
            sys.stderr.write("uci: unsupported flag %s\n" % flag)
            return 1
    if savedir is None:
        savedir = os.path.join(os.path.dirname(os.path.abspath(confdir)), ".uci-staged")
    log = os.environ.get("FAKEUCI_LOG")
    if log:
        with open(log, "a", encoding="utf-8") as f:
            f.write(" ".join(sys.argv[1:]) + "\n")
    fail_on = os.environ.get("FAKEUCI_FAIL_ON")
    if fail_on and fnmatch.fnmatchcase(" ".join(args), fail_on):
        if not QUIET:
            sys.stderr.write("uci: injected failure\n")
        return 1
    store = Store(confdir, savedir)
    try:
        run(store, args)
    except UsageError:
        sys.stderr.write("Usage: uci [<options>] <command> [<arguments>]\n")
        return 255
    except UciError as e:
        if not QUIET:
            sys.stderr.write("uci: %s\n" % e)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
