# shellcheck shell=sh
# Read UCI packages into a normalized "dump" and query / patch it.
#
# `uci -n export PKG` is the only read format we parse (uci file.c
# uci_export_package): "config TYPE 'NAME'" then "\toption NAME 'VALUE'" /
# "\tlist NAME 'VALUE'", where a ' inside a value is written as '\''.
# It is the only uci output that tells an option from a one-element list
# and that names anonymous sections ("cfgXXXXXX", stable until the file is
# rewritten by a commit).
#
# Dump: one record per line, TAB separated, the value is the rest of the
# line (it may contain TABs and spaces, never a newline):
#   S <sec> <type>          section
#   O <sec> <opt> <value>   option
#   L <sec> <opt> <value>   list element (one record per element, in order)
#   E <sec> <opt>           value spanning lines (not supported; never touched)
# Values of options whose name contains key/password/secret/psk are replaced
# by *** so no secret is ever written to a work file.
#
# Ops (what apply runs, what plan prints), TAB separated, 5 fields:
#   section <pkg> <sec> ""    <type>
#   set     <pkg> <sec> <opt> <value>
#   setkey  <pkg> <sec> <opt> ""       value = omesh.main.key, read at run time
#   add_list|del_list <pkg> <sec> <opt> <value>
#   delete  <pkg> <sec> [<opt>] ""

# shellcheck disable=SC2016  # awk programs
UDUMP_AWK='
function pv(s,    i, c, n, inq, out) {
	out = ""; inq = 0; n = length(s)
	for (i = 1; i <= n; i++) {
		c = substr(s, i, 1)
		if (inq) { if (c == q) inq = 0; else out = out c }
		else if (c == q) inq = 1
		else if (c == "\\") { i++; out = out substr(s, i, 1) }
		else out = out c
	}
	V = out
	return !inq
}
BEGIN { T = "\t"; cont = 0; sec = "" }
cont { buf = buf "\n" $0; if (pv(buf)) { print "E" T cs T co; cont = 0 }; next }
substr($0, 1, 7) == "config " {
	rest = substr($0, 8); sp = index(rest, " ")
	if (sp) { ty = substr(rest, 1, sp - 1); pv(substr(rest, sp + 1)); sec = V }
	else { ty = rest; sec = "" }
	print "S" T sec T ty
	next
}
substr($0, 1, 1) == "\t" {
	line = substr($0, 2); sp = index(line, " ")
	if (!sp) next
	kw = substr(line, 1, sp - 1)
	if (kw != "option" && kw != "list") next
	line = substr(line, sp + 1); sp = index(line, " ")
	if (!sp) next
	o = substr(line, 1, sp - 1); rest = substr(line, sp + 1)
	if (!pv(rest)) { cont = 1; buf = rest; cs = sec; co = o; next }
	if (o ~ /key|password|secret|psk/) V = "***"
	print (kw == "list" ? "L" : "O") T sec T o T V
}
'

# udump PKG OUT: write the dump of PKG to OUT. rc 1 (and empty OUT) if the
# package does not exist.
# rc 0 ok, 1 the config file does not exist, 2 uci cannot read it.
# OUT.raw holds unmasked secrets for a moment; it lives in the work dir, and
# work_init purges the work dirs of killed runs.
udump() {
	if uci -q -n export "$1" >"$2.raw" 2>/dev/null; then
		awk -v q="'" "$UDUMP_AWK" "$2.raw" >"$2"
		rm -f "$2.raw"
		return 0
	fi
	rm -f "$2.raw"
	: >"$2"
	[ -f "$OMESH_CONF/$1" ] && return 2
	return 1
}

# d_get DUMP SEC OPT: value of a plain option. rc 1 if absent or a list.
d_get() {
	_DS="$2" _DO="$3" awk -F "$TAB" '
		$1 == "O" && $2 == ENVIRON["_DS"] && $3 == ENVIRON["_DO"] {
			print substr($0, length($1 $2 $3) + 4); f = 1
		}
		END { exit !f }' "$1"
}

# d_info DUMP SEC OPT: kind (O, L or E) on the first line, then the values;
# nothing if absent. One process instead of d_kind + d_vals.
d_info() {
	_DS="$2" _DO="$3" awk -F "$TAB" '
		$1 != "S" && $2 == ENVIRON["_DS"] && $3 == ENVIRON["_DO"] {
			if (!k) { k = $1; print k }
			if ($1 != "E") print substr($0, length($1 $2 $3) + 4)
		}' "$1"
}

# info_split INFO: sets _ik (kind) and _iv (values, newline separated)
info_split() {
	_ik="${1%%"$NL"*}"
	case "$1" in
	*"$NL"*) _iv="${1#*"$NL"}" ;;
	*) _iv="" ;;
	esac
}

# d_eval_sec DUMP SEC PREFIX: shell assignments PREFIX<opt>='value' for the
# plain options of SEC (option names are [A-Za-z0-9_]), for eval.
# Each ' becomes '\'' by plain concatenation: how gsub treats a backslash in
# its replacement differs between awks (busybox awk drops it, which breaks
# the quoting; found by CI with busybox applets first on PATH).
d_eval_sec() {
	_DS="$2" _DP="$3" awk -F "$TAB" -v q="'" '
		$1 == "O" && $2 == ENVIRON["_DS"] && $3 ~ /^[A-Za-z0-9_]+$/ {
			v = substr($0, length($1 $2 $3) + 4)
			out = ""
			while ((i = index(v, q)) > 0) {
				out = out substr(v, 1, i - 1) q "\\" q q
				v = substr(v, i + 1)
			}
			print ENVIRON["_DP"] $3 "=" q out v q
		}' "$1"
}

# d_vals DUMP SEC OPT: option value or list elements, one per line.
d_vals() {
	_DS="$2" _DO="$3" awk -F "$TAB" '
		($1 == "O" || $1 == "L") && $2 == ENVIRON["_DS"] && $3 == ENVIRON["_DO"] {
			print substr($0, length($1 $2 $3) + 4)
		}' "$1"
}

# d_words DUMP SEC OPT: like d_vals, but every value split on whitespace
# (netifd reads `option ports 'lan1 lan2'` like a list)
d_words() {
	_DS="$2" _DO="$3" awk -F "$TAB" '
		($1 == "O" || $1 == "L") && $2 == ENVIRON["_DS"] && $3 == ENVIRON["_DO"] {
			n = split(substr($0, length($1 $2 $3) + 4), w, /[ \t]+/)
			for (i = 1; i <= n; i++) if (w[i] != "") print w[i]
		}' "$1"
}

# d_kind DUMP SEC OPT: prints O, L or E; nothing if absent.
d_kind() {
	_DS="$2" _DO="$3" awk -F "$TAB" '
		$1 != "S" && $2 == ENVIRON["_DS"] && $3 == ENVIRON["_DO"] { print $1; exit }' "$1"
}

# d_type DUMP SEC: section type. rc 1 if absent.
d_type() {
	_DS="$2" awk -F "$TAB" '
		$1 == "S" && $2 == ENVIRON["_DS"] { print $3; f = 1; exit }
		END { exit !f }' "$1"
}

# d_secs DUMP [TYPE]: section names in order.
d_secs() {
	_DT="${2:-}" awk -F "$TAB" '
		$1 == "S" && (ENVIRON["_DT"] == "" || $3 == ENVIRON["_DT"]) { print $2 }' "$1"
}

# d_find DUMP TYPE OPT VALUE: sections of TYPE whose plain option OPT is VALUE.
d_find() {
	_DT="$2" _DO="$3" _DV="$4" awk -F "$TAB" '
		$1 == "S" { t[$2] = $3; order[++n] = $2 }
		$1 == "O" && $3 == ENVIRON["_DO"] && substr($0, length($1 $2 $3) + 4) == ENVIRON["_DV"] { hit[$2] = 1 }
		END { for (i = 1; i <= n; i++) if (t[order[i]] == ENVIRON["_DT"] && hit[order[i]]) print order[i] }' "$1"
}

# d_apply OPS PKG DUMP: print DUMP with the ops of PKG applied, the way uci
# would apply them (used to compute on a virtual config without staging).
d_apply() {
	_DP="$2" awk -F "$TAB" '
		function val(s, k,    i) { for (i = 0; i < k; i++) s = substr(s, index(s, FS) + 1); return s }
		function add(r) { n++; rec[n] = r; split(r, f, FS); rt[n] = f[1]; rs[n] = f[2]; ro[n] = (f[1] == "S" ? "" : f[3]); rv[n] = (f[1] == "S" ? f[3] : val(r, 3)) }
		function findsec(s,    i) { for (i = 1; i <= n; i++) if (!dead[i] && rt[i] == "S" && rs[i] == s) return i; return 0 }
		function kill(s, o, kind, v,    i) {
			for (i = 1; i <= n; i++)
				if (!dead[i] && rt[i] != "S" && rs[i] == s && ro[i] == o && (kind == "" || (rt[i] == kind && rv[i] == v))) dead[i] = 1
		}
		FILENAME == ARGV[1] { if ($2 == ENVIRON["_DP"]) { m++; op[m] = $1; os[m] = $3; oo[m] = $4; ov[m] = val($0, 4) } next }
		{ add($0) }
		END {
			for (j = 1; j <= m; j++) {
				s = os[j]; o = oo[j]; v = ov[j]; i = findsec(s)
				if (op[j] == "section") {
					if (i) { rv[i] = v; rec[i] = "S" FS s FS v } else add("S" FS s FS v)
				} else if (!i) {
					continue
				} else if (op[j] == "set" || op[j] == "setkey") {
					kill(s, o, "", ""); add("O" FS s FS o FS (op[j] == "setkey" ? "***" : v))
				} else if (op[j] == "add_list") {
					for (k = 1; k <= n; k++) if (!dead[k] && rt[k] == "O" && rs[k] == s && ro[k] == o) { rt[k] = "L"; rec[k] = "L" FS s FS o FS rv[k] }
					add("L" FS s FS o FS v)
				} else if (op[j] == "del_list") {
					kill(s, o, "L", v)
				} else if (op[j] == "delete") {
					if (o == "") { dead[i] = 1; for (k = 1; k <= n; k++) if (rs[k] == s) dead[k] = 1 }
					else kill(s, o, "", "")
				}
			}
			for (i = 1; i <= n; i++) if (!dead[i]) print rec[i]
		}' "$1" "$3"
}

# op_emit OPSFILE OP PKG SEC OPT VALUE
op_emit() {
	printf '%s\t%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5" "$6" >>"$1"
}

# op_split LINE: sets _op _pkg _sec _opt _val
op_split() {
	_r="$1"
	_op="${_r%%"$TAB"*}"
	_r="${_r#*"$TAB"}"
	_pkg="${_r%%"$TAB"*}"
	_r="${_r#*"$TAB"}"
	_sec="${_r%%"$TAB"*}"
	_r="${_r#*"$TAB"}"
	_opt="${_r%%"$TAB"*}"
	_val="${_r#*"$TAB"}"
}

# op_print OPSFILE: human/shell readable form, the key shown as ***
op_print() {
	while IFS= read -r _line; do
		op_split "$_line"
		case "$_op" in
		section) printf '%s\n' "uci set $_pkg.$_sec=$_val" ;;
		set) printf '%s\n' "uci set $_pkg.$_sec.$_opt=$(shq "$_val")" ;;
		setkey) printf '%s\n' "uci set $_pkg.$_sec.$_opt='***'" ;;
		add_list | del_list) printf '%s\n' "uci $_op $_pkg.$_sec.$_opt=$(shq "$_val")" ;;
		delete) printf '%s\n' "uci delete $_pkg.$_sec${_opt:+.$_opt}" ;;
		comment) printf '%s\n' "# $_val" ;;
		esac
	done <"$1"
}

# op_run OPSFILE KEY: stage every op with uci (one argument per value, never
# `uci batch`). rc 1 on the first failure.
op_run() {
	_key="$2"
	while IFS= read -r _line; do
		op_split "$_line"
		case "$_op" in
		section) uci set "$_pkg.$_sec=$_val" ;;
		set) uci set "$_pkg.$_sec.$_opt=$_val" ;;
		setkey) uci set "$_pkg.$_sec.$_opt=$_key" ;;
		add_list) uci add_list "$_pkg.$_sec.$_opt=$_val" ;;
		del_list) uci del_list "$_pkg.$_sec.$_opt=$_val" ;;
		delete) uci delete "$_pkg.$_sec${_opt:+.$_opt}" ;;
		comment) true ;;
		*) false ;;
		esac || {
			log "uci $_op $_pkg.$_sec${_opt:+.$_opt} failed"
			return 1
		}
	done <"$1"
	return 0
}
