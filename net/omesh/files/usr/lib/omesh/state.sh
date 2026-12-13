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
# /etc/omesh/backup/<NNNNNN>-<YYYYmmddTHHMMSSZ>/: network wireless dhcp state
#   (those that existed) + manifest (<file><TAB><bytes> per line). NNNNNN is a
#   sequence (/etc/omesh/backup.seq), the stamp is UTC. The newest 3 are kept.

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
	# an option set over an option stays in place; anything else is rebuilt
	if [ -n "$5" ] && ! { [ "$5" = O ] && [ "$6" = O ]; }; then
		op_emit "$1" delete "$2" "$3" "$4" ""
	fi
	case "$6" in
	O) op_emit "$1" set "$2" "$3" "$4" "$(printf '%s\n' "$7" | tr '\n' ' ' | sed 's/ *$//')" ;;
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
		cur="$(d_words "$d" "$bsec" ports)"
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
			[ "$pk" = O ] || pk=L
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

# pending_valid: the marker exists and has a token, a backup name and a
# numeric deadline. A marker that exists but is not valid (empty after a
# power cut, edited) means "an apply was in flight": restore the newest
# complete backup.
pending_valid() {
	local t b d
	[ -f "$PENDING_FILE" ] || return 1
	t="$(pending_get token)"
	b="$(pending_get backup)"
	d="$(pending_get deadline)"
	[ -n "$t" ] && [ -n "$b" ] && is_num "$d"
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
# Names are NNNNNN-<UTC stamp>: the 6-digit sequence orders them (it never
# goes back, whatever the clock does); the stamp is only for people.
# manifest: one line per file: <name><TAB><size in bytes>.

# backup_name_ok NAME: <6+ digit sequence>-<YYYYmmddTHHMMSSZ>
backup_name_ok() {
	case "$1" in
	[0-9][0-9][0-9][0-9][0-9][0-9]*-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z) ;;
	*) return 1 ;;
	esac
	is_num "${1%%-*}"
}

is_backup_name() {
	backup_name_ok "$1" && [ -f "$BACKUP_DIR/$1/manifest" ]
}

file_size() {
	wc -c <"$1" | tr -d ' '
}

# backup_complete NAME: every file in the manifest is there with its size
backup_complete() {
	local dir="$BACKUP_DIR/$1" f sz
	is_backup_name "$1" || return 1
	while IFS="$TAB" read -r f sz; do
		[ -n "$f" ] || continue
		[ -f "$dir/$f" ] && is_num "$sz" && [ "$(file_size "$dir/$f")" = "$sz" ] || return 1
	done <"$dir/manifest"
	return 0
}

backup_seq() { # NAME -> sequence number without leading zeros
	local n="${1%%-*}"
	while [ "${n#0}" != "$n" ]; do n="${n#0}"; done
	printf '%s\n' "${n:-0}"
}

# backup_next_seq: max(seq file, every backup dir) + 1, saved in the seq file
backup_next_seq() {
	local max=0 b n f="$OMESH_STATE/backup.seq"
	if [ -f "$f" ]; then
		n="$(cat "$f")"
		is_num "$n" && max="$n"
	fi
	for b in "$BACKUP_DIR"/[0-9][0-9][0-9][0-9][0-9][0-9]*-*; do
		[ -d "$b" ] || continue
		backup_name_ok "${b##*/}" || continue
		n="$(backup_seq "${b##*/}")"
		is_num "$n" && [ "$n" -gt "$max" ] && max="$n"
	done
	max=$((max + 1))
	printf '%s\n' "$max" >"$f.tmp.$$" && mv -f "$f.tmp.$$" "$f" || return 1
	printf '%06d\n' "$max"
}

# backup_create: copy the configs and the state; prints the backup name.
# A failure removes the partial dir.
backup_create() {
	local name seq f dir
	mkdir_private "$OMESH_STATE" && mkdir_private "$BACKUP_DIR" || return 1
	seq="$(backup_next_seq)" || return 1
	name="$seq-$(date -u +%Y%m%dT%H%M%SZ)"
	dir="$BACKUP_DIR/$name"
	mkdir "$dir" && chmod 700 "$dir" || return 1
	if ! backup_fill "$dir"; then
		rm -rf "$dir"
		return 1
	fi
	backup_prune "$name"
	printf '%s\n' "$name"
}

backup_fill() { # DIR
	local f
	: >"$1/manifest.tmp" || return 1
	for f in $CONF_PKGS; do
		[ -f "$OMESH_CONF/$f" ] || continue
		cp "$OMESH_CONF/$f" "$1/$f" && chmod 600 "$1/$f" || return 1
		printf '%s\t%s\n' "$f" "$(file_size "$1/$f")" >>"$1/manifest.tmp" || return 1
	done
	if [ -f "$STATE_FILE" ]; then
		cp "$STATE_FILE" "$1/state" && chmod 600 "$1/state" || return 1
		printf 'state\t%s\n' "$(file_size "$1/state")" >>"$1/manifest.tmp" || return 1
	fi
	chmod 600 "$1/manifest.tmp" && mv -f "$1/manifest.tmp" "$1/manifest"
}

backup_list() { # oldest first (by sequence number)
	local b
	[ -d "$BACKUP_DIR" ] || return 0
	for b in "$BACKUP_DIR"/*; do
		b="${b##*/}"
		is_backup_name "$b" && printf '%s\n' "$b"
	done | sort -n
}

# backup_newest: newest complete backup
backup_newest() {
	local b
	b="$(backup_list | while IFS= read -r b; do
		backup_complete "$b" && printf '%s\n' "$b"
	done | tail -n 1)"
	[ -n "$b" ] && printf '%s\n' "$b"
}

# backup_prune [KEEP_NAME]: keep the newest $BACKUP_KEEP; never delete
# KEEP_NAME (the one just made) nor the one the pending marker names
backup_prune() {
	local keep_name="${1:-}" total b pend
	pend="$(pending_get backup 2>/dev/null)"
	total="$(backup_list | wc -l | tr -d ' ')"
	backup_list | while IFS= read -r b; do
		[ "$total" -gt "$BACKUP_KEEP" ] || break
		[ "$b" = "$keep_name" ] && continue
		[ "$b" = "$pend" ] && continue
		rm -rf "${BACKUP_DIR:?}/$b"
		total=$((total - 1))
	done
}

# backup_restore NAME: configs and state back from the backup (tmp + mv).
# A file that is empty or not the size the manifest says is not restored
# (the others are); rc 1 then.
backup_restore() {
	local dir="$BACKUP_DIR/$1" f sz rc=0 have_state=0
	is_backup_name "$1" || return 1
	while IFS="$TAB" read -r f sz; do
		case "$f" in
		network | wireless | dhcp | state) ;;
		*) continue ;;
		esac
		[ "$f" = state ] && have_state=1
		if [ ! -s "$dir/$f" ] || [ "$(file_size "$dir/$f")" != "$sz" ]; then
			log "error: backup $1: $f is empty or damaged; not restored"
			rc=1
			continue
		fi
		if [ "$f" = state ]; then
			replace_file "$dir/$f" "$STATE_FILE" || rc=1
		else
			replace_file "$dir/$f" "$OMESH_CONF/$f" || rc=1
		fi
	done <"$dir/manifest"
	[ "$have_state" = 1 ] || rm -f "$STATE_FILE"
	sync
	return $rc
}
