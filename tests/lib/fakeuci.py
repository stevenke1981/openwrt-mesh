#!/usr/bin/env python3
"""Minimal fake of OpenWrt's `uci` CLI for host-side tests.

Not a full reimplementation. It supports what omesh uses:
  uci [-q] [-c confdir] [-P savedir] get|set|add|add_list|del_list|delete|
      rename|show|export|commit|revert|changes|batch|import
Config files live in confdir (default $UCI_CONFIG_DIR or /etc/config).
Uncommitted changes live as JSON in savedir (default $UCI_SAVE_DIR or
confdir/../.uci-staged) until `commit`.

Every invocation is appended to $FAKEUCI_LOG when that is set, so tests can
assert which commands ran.
"""

import json
import os
import re
import shlex
import sys

QUIET = False


class UciError(Exception):
    pass


# ---------------------------------------------------------------- parsing

def _tokens(line):
    lex = shlex.shlex(line, posix=True)
    lex.whitespace_split = True
    lex.commenters = "#"
    return list(lex)


def parse_config(text):
    """Return list of sections: {name, type, anon, options: {k: str|list}}."""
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
            if len(tok) > 2:
                cur = {"name": tok[2], "type": stype, "anon": False, "options": {}}
            else:
                cur = {"name": None, "type": stype, "anon": True, "options": {}}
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
    return sections


def _q(val):
    return "'" + val.replace("'", "'\\''") + "'"


def dump_config(sections):
    out = []
    for s in sections:
        if s["anon"]:
            out.append("config %s" % s["type"])
        else:
            out.append("config %s %s" % (s["type"], _q(s["name"])))
        for k, v in s["options"].items():
            if isinstance(v, list):
                for item in v:
                    out.append("\tlist %s %s" % (k, _q(item)))
            else:
                out.append("\toption %s %s" % (k, _q(v)))
        out.append("")
    return "\n".join(out) + ("\n" if out else "")


# ---------------------------------------------------------------- storage

class Store:
    def __init__(self, confdir, savedir):
        self.confdir = confdir
        self.savedir = savedir
        self.cache = {}
        self.counter_file = os.path.join(savedir, ".counter")

    def _staged_path(self, pkg):
        return os.path.join(self.savedir, pkg + ".json")

    def _conf_path(self, pkg):
        return os.path.join(self.confdir, pkg)

    def exists(self, pkg):
        return os.path.exists(self._staged_path(pkg)) or os.path.exists(self._conf_path(pkg))

    def load(self, pkg, create=False):
        if pkg in self.cache:
            return self.cache[pkg]
        if not re.match(r"^[A-Za-z0-9_-]+$", pkg):
            raise UciError("Invalid argument")
        sp = self._staged_path(pkg)
        cp = self._conf_path(pkg)
        if os.path.exists(sp):
            with open(sp, encoding="utf-8") as f:
                data = json.load(f)
        elif os.path.exists(cp):
            with open(cp, encoding="utf-8") as f:
                data = parse_config(f.read())
            self._name_anon(data)
        elif create:
            data = []
        else:
            raise UciError("Entry not found")
        self.cache[pkg] = data
        return data

    def _next_id(self):
        os.makedirs(self.savedir, exist_ok=True)
        n = 0
        if os.path.exists(self.counter_file):
            with open(self.counter_file) as f:
                n = int(f.read().strip() or "0")
        n += 1
        with open(self.counter_file, "w") as f:
            f.write(str(n))
        return "cfg%06x" % (0x10000 + n)

    def _name_anon(self, data):
        for s in data:
            if s["anon"] and s["name"] is None:
                s["name"] = self._next_id()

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
            f.write(dump_config(data))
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


# ---------------------------------------------------------------- addressing

def find_section(data, ref):
    m = re.match(r"^@([A-Za-z0-9_-]+)\[(-?\d+)\]$", ref)
    if m:
        typ, idx = m.group(1), int(m.group(2))
        matches = [s for s in data if s["type"] == typ]
        try:
            return matches[idx]
        except IndexError:
            return None
    for s in data:
        if s["name"] == ref:
            return s
    return None


def split_path(path):
    """pkg[.section[.option]][=value] -> (pkg, sec, opt, value|None)."""
    value = None
    if "=" in path:
        path, value = path.split("=", 1)
    parts = path.split(".")
    if len(parts) > 3 or not parts[0]:
        raise UciError("Invalid argument")
    while len(parts) < 3:
        parts.append(None)
    return parts[0], parts[1], parts[2], value


# ---------------------------------------------------------------- commands

def cmd_get(store, arg):
    pkg, sec, opt, _ = split_path(arg)
    data = store.load(pkg)
    s = find_section(data, sec) if sec else None
    if s is None:
        raise UciError("Entry not found")
    if opt is None:
        print(s["type"])
        return
    if opt not in s["options"]:
        raise UciError("Entry not found")
    v = s["options"][opt]
    print(" ".join(v) if isinstance(v, list) else v)


def cmd_set(store, arg):
    pkg, sec, opt, value = split_path(arg)
    if value is None or sec is None:
        raise UciError("Invalid argument")
    data = store.load(pkg, create=True)
    s = find_section(data, sec)
    if opt is None:
        if s is None:
            if sec.startswith("@"):
                raise UciError("Entry not found")
            data.append({"name": sec, "type": value, "anon": False, "options": {}})
        else:
            s["type"] = value
    else:
        if s is None:
            raise UciError("Entry not found")
        s["options"][opt] = value
    store.stage(pkg)


def cmd_add(store, pkg, typ):
    data = store.load(pkg, create=True)
    name = store._next_id()
    data.append({"name": name, "type": typ, "anon": True, "options": {}})
    store.stage(pkg)
    print(name)


def cmd_add_list(store, arg):
    pkg, sec, opt, value = split_path(arg)
    if value is None or opt is None:
        raise UciError("Invalid argument")
    data = store.load(pkg)
    s = find_section(data, sec)
    if s is None:
        raise UciError("Entry not found")
    cur = s["options"].get(opt)
    if cur is None:
        cur = []
    elif not isinstance(cur, list):
        cur = [cur]
    cur.append(value)
    s["options"][opt] = cur
    store.stage(pkg)


def cmd_del_list(store, arg):
    pkg, sec, opt, value = split_path(arg)
    if value is None or opt is None:
        raise UciError("Invalid argument")
    data = store.load(pkg)
    s = find_section(data, sec)
    if s is None:
        raise UciError("Entry not found")
    cur = s["options"].get(opt)
    if isinstance(cur, list):
        s["options"][opt] = [v for v in cur if v != value]
        if not s["options"][opt]:
            del s["options"][opt]
    store.stage(pkg)


def cmd_delete(store, arg):
    pkg, sec, opt, value = split_path(arg)
    data = store.load(pkg)
    s = find_section(data, sec)
    if s is None:
        raise UciError("Entry not found")
    if opt is None:
        data.remove(s)
    else:
        if opt not in s["options"]:
            raise UciError("Entry not found")
        if value is not None and isinstance(s["options"][opt], list):
            s["options"][opt] = [v for v in s["options"][opt] if v != value]
        else:
            del s["options"][opt]
    store.stage(pkg)


def cmd_rename(store, arg):
    pkg, sec, opt, value = split_path(arg)
    if value is None:
        raise UciError("Invalid argument")
    data = store.load(pkg)
    s = find_section(data, sec)
    if s is None:
        raise UciError("Entry not found")
    if opt is None:
        s["name"] = value
        s["anon"] = False
    else:
        s["options"][value] = s["options"].pop(opt)
    store.stage(pkg)


def show_lines(store, pkg, sec_ref=None):
    data = store.load(pkg)
    out = []
    for s in data:
        if sec_ref and s is not find_section(data, sec_ref):
            continue
        label = s["name"]
        out.append("%s.%s=%s" % (pkg, label, s["type"]))
        for k, v in s["options"].items():
            if isinstance(v, list):
                out.append("%s.%s.%s=%s" % (pkg, label, k, " ".join(_q(i) for i in v)))
            else:
                out.append("%s.%s.%s=%s" % (pkg, label, k, _q(v)))
    return out


def cmd_show(store, arg):
    if arg is None:
        pkgs = sorted(set(os.listdir(store.confdir)) | set(store.staged_pkgs()))
        for p in pkgs:
            if not p.startswith("."):
                print("\n".join(show_lines(store, p)))
        return
    pkg, sec, opt, _ = split_path(arg)
    if opt is not None:
        data = store.load(pkg)
        s = find_section(data, sec)
        if s is None or opt not in s["options"]:
            raise UciError("Entry not found")
        v = s["options"][opt]
        val = " ".join(_q(i) for i in v) if isinstance(v, list) else _q(v)
        print("%s.%s.%s=%s" % (pkg, s["name"], opt, val))
        return
    if sec is not None and find_section(store.load(pkg), sec) is None:
        raise UciError("Entry not found")
    lines = show_lines(store, pkg, sec)
    if lines:
        print("\n".join(lines))


def cmd_export(store, pkg):
    data = store.load(pkg)
    sys.stdout.write("package %s\n\n" % pkg)
    sys.stdout.write(dump_config(data))


def cmd_import(store, pkg, text):
    store.cache[pkg] = parse_config(text)
    store._name_anon(store.cache[pkg])
    store.stage(pkg)


def cmd_commit(store, pkg):
    pkgs = [pkg] if pkg else store.staged_pkgs()
    for p in pkgs:
        store.commit(p)


def cmd_revert(store, arg):
    pkg = split_path(arg)[0]
    store.revert(pkg)


def cmd_changes(store, pkg):
    for p in ([pkg] if pkg else store.staged_pkgs()):
        if p in store.staged_pkgs():
            print("%s (staged)" % p)


def run(store, argv, stdin_text=None):
    if not argv:
        raise UciError("usage")
    cmd, rest = argv[0], argv[1:]
    a1 = rest[0] if rest else None
    if cmd == "get":
        cmd_get(store, a1)
    elif cmd == "set":
        cmd_set(store, a1)
    elif cmd == "add":
        if len(rest) != 2:
            raise UciError("Invalid argument")
        cmd_add(store, rest[0], rest[1])
    elif cmd == "add_list":
        cmd_add_list(store, a1)
    elif cmd == "del_list":
        cmd_del_list(store, a1)
    elif cmd == "delete":
        cmd_delete(store, a1)
    elif cmd == "rename":
        cmd_rename(store, a1)
    elif cmd == "show":
        cmd_show(store, a1)
    elif cmd == "export":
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
        raise UciError("unknown command %s" % cmd)


def main():
    global QUIET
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
        elif flag == "-c":
            confdir = args.pop(0)
        elif flag == "-P" or flag == "-p":
            savedir = args.pop(0)
        elif flag in ("-n", "-N", "-S", "-X"):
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
    store = Store(confdir, savedir)
    try:
        run(store, args)
    except UciError as e:
        if not QUIET:
            sys.stderr.write("uci: %s\n" % e)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
