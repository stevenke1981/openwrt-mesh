# shellcheck shell=sh
# State file, pending marker and backups.
#
# /etc/omesh/state (mode 600, replaced atomically). First line
# "omesh-state<TAB>1". Records are TAB separated; the last field is the rest
# of the line, so values may contain spaces and TABs (never a newline):
#   sec<TAB><pkg><TAB><section>                 section omesh created
#   opt<TAB><pkg><TAB><sec><TAB><opt><TAB><kind> foreign option omesh changed;
#                                               kind = prior form: absent|option|list
#   val<TAB><pkg><TAB><sec><TAB><opt><TAB><value> prior value (option: one line,
#                                               list: one line per element, in order)
#   br<TAB><bridge name><TAB>kind<TAB><O|L|->   the LAN bridge's prior `ports` form
#   br<TAB><bridge name><TAB>prior<TAB><port>   its prior ports, in order
#   br<TAB><bridge name><TAB>post<TAB><port>    its ports as omesh left them
# The bridge is identified by its `name` option because an anonymous
# section's cfgXXXXXX name changes when the file is rewritten.
#
# /etc/omesh/pending (mode 600): token=, backup=, deadline= (epoch s), op=
# /etc/omesh/backup/<YYYYmmdd-HHMMSS[-N]>/: network wireless dhcp state (those
#   that existed) + manifest (their names). The newest 3 are kept.

STATE_FILE="$OMESH_STATE/state"
PENDING_FILE="$OMESH_STATE/pending"
BACKUP_DIR="$OMESH_STATE/backup"
BACKUP_KEEP=3
CONF_PKGS="network wireless dhcp"

# Dumps live in $W/<pkg>.<gen>: gen 0 = the config as uci sees it now (incl.
# staged changes), gen 1 = gen 0 with omesh's previous changes reverted.

# st_vals STATE PKG SEC OPT: prior values recorded for that option
st_vals() {
	_SP="$2" _SS="$3" _SO="$4" awk -F "$TAB" '
		$1 == "val" && $2 == ENVIRON["_SP"] && $3 == ENVIRON["_SS"] && $4 == ENVIRON["_SO"] {
			print substr($0, length($1 $2 $3 $4) + 5)
		}' "$1"
}

# st_br STATE NAME WHAT: bridge record values (WHAT = kind|prior|post)
st_br() {
	_SB="$2" _SW="$3" awk -F "$TAB" '
		$1 == "br" && $2 == ENVIRON["_SB"] && $3 == ENVIRON["_SW"] { print substr($0, length($1 $2 $3) + 4) }' "$1"
}

# bridge_sec DUMP NAME: section of `config device` type bridge named NAME
bridge_sec() {
	local s
	for s in $(d_find "$1" device name "$2"); do
		if [ "$(d_get "$1" "$s" type)" = bridge ]; then
			printf '%s\n' "$s"
			return 0
		fi
	done
	return 1
}

# write_list_ops OPS PKG SEC OPT CURKIND KIND VALUES: make SEC.OPT hold
# exactly VALUES (newline separated) in form KIND (O|L|-)
write_list_ops() {
	local v
	[ -n "$5" ] && op_emit "$1" delete "$2" "$3" "$4" ""
	case "$6" in
	O) op_emit "$1" set "$2" "$3" "$4" "$7" ;;
	L)
		while IFS= read -r v; do
			op_emit "$1" add_list "$2" "$3" "$4" "$v"
		done <<EOF
$7
EOF
		;;
	esac
}

# state_revert_ops STATE OPS: ops that undo what STATE records, computed
# against the generation-0 dumps
state_revert_ops() {
	local st="$1" ops="$2" line kind pkg sec opt d cur ck prior name bsec post pk target v
	[ -f "$st" ] || return 0
	if [ "$(head -n 1 "$st")" != "omesh-state${TAB}1" ]; then
		log "warning: $st has an unknown format; ignoring it"
		return 0
	fi
	# sections omesh created
	grep "^sec$TAB" "$st" | while IFS= read -r line; do
		line="${line#*"$TAB"}"
		pkg="${line%%"$TAB"*}"
		sec="${line#*"$TAB"}"
		{ is_secname "$pkg" && is_secname "$sec"; } || continue
		d="$W/$pkg.0"
		[ -f "$d" ] && d_type "$d" "$sec" >/dev/null && op_emit "$ops" delete "$pkg" "$sec" "" ""
	done
	# foreign options: back to their prior value / form
	grep "^opt$TAB" "$st" | while IFS= read -r line; do
		line="${line#*"$TAB"}"
		pkg="${line%%"$TAB"*}"
		line="${line#*"$TAB"}"
		sec="${line%%"$TAB"*}"
		line="${line#*"$TAB"}"
		opt="${line%%"$TAB"*}"
		kind="${line#*"$TAB"}"
		{ is_secname "$pkg" && is_secname "$sec" && is_secname "$opt"; } || continue
		d="$W/$pkg.0"
		if ! [ -f "$d" ] || ! d_type "$d" "$sec" >/dev/null; then
			log "note: $pkg.$sec no longer exists; not restoring its option $opt"
			continue
		fi
		ck="$(d_kind "$d" "$sec" "$opt")"
		[ "$ck" = E ] && { log "note: $pkg.$sec.$opt has a multi-line value; left alone"; continue; }
		cur="$(d_vals "$d" "$sec" "$opt")"
		prior="$(st_vals "$st" "$pkg" "$sec" "$opt")"
		case "$kind" in
		absent) [ -n "$ck" ] && op_emit "$ops" delete "$pkg" "$sec" "$opt" "" ;;
		option) [ "$ck" = O ] && [ "$cur" = "$prior" ] || op_emit "$ops" set "$pkg" "$sec" "$opt" "$prior" ;;
		list) [ "$ck" = L ] && [ "$cur" = "$prior" ] || write_list_ops "$ops" "$pkg" "$sec" "$opt" "$ck" L "$prior" ;;
		esac
	done
	# the LAN bridge ports
	d="$W/network.0"
	grep "^br$TAB" "$st" | cut -f 2 | sort -u | while IFS= read -r name; do
		[ -n "$name" ] || continue
		if ! bsec="$(bridge_sec "$d" "$name")"; then
			log "note: bridge '$name' no longer exists; not restoring its ports"
			continue
		fi
		ck="$(d_kind "$d" "$bsec" ports)"
		cur="$(d_vals "$d" "$bsec" ports)"
		pk="$(st_br "$st" "$name" kind)"
		prior="$(st_br "$st" "$name" prior)"
		post="$(st_br "$st" "$name" post)"
		if [ "$cur" = "$post" ]; then
			target="$prior"
			[ -n "$prior" ] || pk=-
		else
			# changed since apply: only take back what omesh did
			target=""
			while IFS= read -r v; do
				[ -n "$v" ] || continue
				printf '%s\n' "$prior" | grep -qxF -- "$v" || ! printf '%s\n' "$post" | grep -qxF -- "$v" || continue
				target="${target:+$target$NL}$v"
			done <<EOF
$cur
EOF
			while IFS= read -r v; do
				[ -n "$v" ] || continue
				printf '%s\n' "$post" | grep -qxF -- "$v" && continue
				printf '%s\n' "$target" | grep -qxF -- "$v" && continue
				target="${target:+$target$NL}$v"
			done <<EOF
$prior
EOF
			pk=L
			[ -n "$target" ] || pk=-
		fi
		[ "$cur" = "$target" ] && { [ "$ck" = "$pk" ] || { [ -z "$ck" ] && [ "$pk" = - ]; }; } && continue
		write_list_ops "$ops" network "$bsec" ports "$ck" "$pk" "$target"
	done
	return 0
}

# ---------------------------------------------------------------- pending

pending_get() { # KEY
	[ -f "$PENDING_FILE" ] || return 1
	sed -n "s/^$1=//p" "$PENDING_FILE" | head -n 1
}

pending_write() { # TOKEN BACKUP DEADLINE OP
	mkdir_private "$OMESH_STATE" || return 1
	printf 'token=%s\nbackup=%s\ndeadline=%s\nop=%s\n' "$1" "$2" "$3" "$4" >"$PENDING_FILE.tmp.$$" &&
		chmod 600 "$PENDING_FILE.tmp.$$" &&
		mv -f "$PENDING_FILE.tmp.$$" "$PENDING_FILE"
}

pending_clear() {
	rm -f "$PENDING_FILE"
}

# ---------------------------------------------------------------- backups

is_backup_name() {
	case "$1" in
	'' | *[!0-9-]*) return 1 ;;
	esac
	[ -f "$BACKUP_DIR/$1/manifest" ]
}

# backup_create: copy the configs and the state; prints the backup name
backup_create() {
	local name base n f
	mkdir_private "$OMESH_STATE" && mkdir_private "$BACKUP_DIR" || return 1
	base="$(date +%Y%m%d-%H%M%S)"
	name="$base"
	n=0
	while ! mkdir "$BACKUP_DIR/$name" 2>/dev/null; do
		n=$((n + 1))
		[ "$n" -lt 100 ] || return 1
		name="$base-$n"
	done
	chmod 700 "$BACKUP_DIR/$name" || return 1
	: >"$BACKUP_DIR/$name/manifest.tmp"
	for f in $CONF_PKGS; do
		[ -f "$OMESH_CONF/$f" ] || continue
		cp "$OMESH_CONF/$f" "$BACKUP_DIR/$name/$f" && chmod 600 "$BACKUP_DIR/$name/$f" || return 1
		printf '%s\n' "$f" >>"$BACKUP_DIR/$name/manifest.tmp"
	done
	if [ -f "$STATE_FILE" ]; then
		cp "$STATE_FILE" "$BACKUP_DIR/$name/state" && chmod 600 "$BACKUP_DIR/$name/state" || return 1
		echo state >>"$BACKUP_DIR/$name/manifest.tmp"
	fi
	chmod 600 "$BACKUP_DIR/$name/manifest.tmp" &&
		mv -f "$BACKUP_DIR/$name/manifest.tmp" "$BACKUP_DIR/$name/manifest" || return 1
	backup_prune
	printf '%s\n' "$name"
}

backup_list() { # oldest first
	local b
	[ -d "$BACKUP_DIR" ] || return 0
	for b in "$BACKUP_DIR"/*; do
		b="${b##*/}"
		is_backup_name "$b" && printf '%s\n' "$b"
	done | sort
}

backup_newest() {
	local b
	b="$(backup_list | tail -n 1)"
	[ -n "$b" ] && printf '%s\n' "$b"
}

backup_prune() {
	local keep="${1:-$BACKUP_KEEP}" total b
	total="$(backup_list | wc -l | tr -d ' ')"
	backup_list | while IFS= read -r b; do
		[ "$total" -gt "$keep" ] || break
		[ "$b" = "$(pending_get backup 2>/dev/null)" ] && continue
		rm -rf "${BACKUP_DIR:?}/$b"
		total=$((total - 1))
	done
}

# backup_restore NAME: configs and state back from the backup (tmp + mv)
backup_restore() {
	local dir="$BACKUP_DIR/$1" f rc=0
	is_backup_name "$1" || return 1
	while IFS= read -r f; do
		case "$f" in
		network | wireless | dhcp) replace_file "$dir/$f" "$OMESH_CONF/$f" || rc=1 ;;
		esac
	done <"$dir/manifest"
	if grep -qx state "$dir/manifest"; then
		replace_file "$dir/state" "$STATE_FILE" || rc=1
	else
		rm -f "$STATE_FILE"
	fi
	return $rc
}
