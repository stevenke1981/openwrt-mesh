# shellcheck shell=sh disable=SC2034  # EX_* are used by the files that source this
# omesh shared helpers. Sourced by /usr/sbin/omesh and lib modules.
# Runs under busybox ash on OpenWrt; keep to POSIX sh (no arrays, no [[ ]],
# no local -a, no $'..'). `local` is allowed: busybox ash, dash and bash have it.

# Prefix for every absolute path we touch, so host tests can run in a temp root.
OMESH_ROOT="${OMESH_ROOT:-}"
OMESH_LIB="${OMESH_LIB:-$OMESH_ROOT/usr/lib/omesh}"
OMESH_STATE="${OMESH_STATE:-$OMESH_ROOT/etc/omesh}"   # state, pending, backups (persistent)
OMESH_RUN="${OMESH_RUN:-$OMESH_ROOT/tmp/omesh}"       # runtime state (tmpfs)
OMESH_CONF="${OMESH_CONF:-$OMESH_ROOT/etc/config}"    # UCI config dir

# Exit codes (contract between the CLI, init script, docs and tests).
EX_OK=0
EX_ERR=1        # unexpected failure
EX_USAGE=2      # bad command line
EX_CONFIG=3     # /etc/config/omesh invalid or incomplete
EX_PREREQ=4     # missing package / kernel module / radio capability
EX_APPLY=5      # applying failed; previous config restored
EX_NOBACKUP=6   # rollback requested but no backup exists
EX_PENDING=7    # an apply is waiting for confirm; refuse a second one

OMESH_VERBOSE="${OMESH_VERBOSE:-0}"
OMESH_LOGFILE="${OMESH_LOGFILE:-}"

TAB="$(printf '\t')"
NL='
'

# log MESSAGE: stderr, syslog (logger -t omesh) and $OMESH_LOGFILE if set.
# Never pass secrets to it.
log() {
	printf '%s\n' "omesh: $*" >&2
	[ -n "$OMESH_LOGFILE" ] && printf '%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) $*" >>"$OMESH_LOGFILE" 2>/dev/null
	command -v logger >/dev/null 2>&1 && logger -t omesh -- "$*" 2>/dev/null
	return 0
}

# say MESSAGE: user-facing stdout line, also kept in $OMESH_LOGFILE.
say() {
	printf '%s\n' "$*"
	[ -n "$OMESH_LOGFILE" ] && printf '%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) $*" >>"$OMESH_LOGFILE" 2>/dev/null
	return 0
}

debug() {
	[ "$OMESH_VERBOSE" = 1 ] && printf '%s\n' "omesh[debug]: $*" >&2
	return 0
}

die() { # code message...
	_code="$1"
	shift
	log "error: $*"
	exit "$_code"
}

# cfg_get SECTION OPTION [DEFAULT] -> value of omesh.SECTION.OPTION
cfg_get() {
	_v="$(uci -q get "omesh.$1.$2")" || _v="${3:-}"
	printf '%s' "$_v"
}

# is_true VALUE: UCI boolean (1/yes/on/true/enabled)
is_true() {
	case "$1" in
	1 | yes | on | true | enabled) return 0 ;;
	*) return 1 ;;
	esac
}

# is_uint VALUE: decimal integer without sign, at most 9 digits
is_uint() {
	case "$1" in
	'' | *[!0-9]*) return 1 ;;
	??????????*) return 1 ;;
	esac
	return 0
}

# is_num VALUE: decimal integer without sign, at most 18 digits (epoch
# seconds, sizes, pids; shell arithmetic is 64-bit on ash and dash)
is_num() {
	case "$1" in
	'' | *[!0-9]*) return 1 ;;
	???????????????????*) return 1 ;;
	esac
	return 0
}

now() {
	date +%s
}

# shq VALUE: single-quoted for display / copy-paste into a shell
shq() {
	printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# mkdir_private DIR: create DIR (and parents) with mode 700
mkdir_private() {
	mkdir -p "$1" && chmod 700 "$1"
}

# ---------------------------------------------------------------- work dir

W=""
LOCK_HELD=0

WAITER_PIDFILE=""

cleanup() {
	[ -n "$W" ] && [ -d "$W" ] && rm -rf "$W"
	W=""
	[ -n "$WAITER_PIDFILE" ] && rm -f "$WAITER_PIDFILE"
	WAITER_PIDFILE=""
	lock_release
	return 0
}

# work_purge: remove work dirs of omesh runs that died (SIGKILL, power
# loss leaves none: tmpfs). Only $OMESH_RUN/work.<pid>.* whose pid is gone.
work_purge() {
	local d p
	for d in "$OMESH_RUN"/work.*.*; do
		[ -d "$d" ] || continue
		p="${d#"$OMESH_RUN"/work.}"
		p="${p%%.*}"
		is_num "$p" || continue
		[ "$p" = "$$" ] && continue
		kill -0 "$p" 2>/dev/null && continue
		rm -rf "$d"
	done
	return 0
}

# work_init: private temp dir $W on tmpfs, removed on exit
work_init() {
	mkdir_private "$OMESH_RUN" || die "$EX_ERR" "cannot create $OMESH_RUN"
	work_purge
	W="$(mktemp -d "$OMESH_RUN/work.$$.XXXXXX")" || die "$EX_ERR" "cannot create a work dir"
	chmod 700 "$W"
	trap cleanup EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
}

# ---------------------------------------------------------------- lock
# mkdir-based: atomic on every filesystem and testable on the host. The
# holder's pid is stored inside; a lock whose holder is gone is removed.
# The dir lives on tmpfs, so a reboot clears it.

lock_acquire() { # [timeout_seconds]
	_lt="${1:-30}"
	_ld="$OMESH_RUN/lock"
	mkdir_private "$OMESH_RUN" || return 1
	while :; do
		if mkdir "$_ld" 2>/dev/null; then
			echo "$$" >"$_ld/pid"
			LOCK_HELD=1
			return 0
		fi
		_lp="$(cat "$_ld/pid" 2>/dev/null)"
		if [ -n "$_lp" ] && ! kill -0 "$_lp" 2>/dev/null; then
			log "removing stale lock of pid $_lp"
			rm -f "$_ld/pid"
			rmdir "$_ld" 2>/dev/null
			continue
		fi
		if [ "$_lt" -le 0 ]; then
			# the holder writes its pid right after mkdir: still no pid after
			# the whole timeout means it was killed in between
			if [ -z "$_lp" ]; then
				log "removing stale lock without a pid"
				rm -f "$_ld/pid"
				rmdir "$_ld" 2>/dev/null
				continue
			fi
			return 1
		fi
		_lt=$((_lt - 1))
		sleep 1
	done
}

lock_release() {
	[ "$LOCK_HELD" = 1 ] || return 0
	rm -f "$OMESH_RUN/lock/pid"
	rmdir "$OMESH_RUN/lock" 2>/dev/null
	LOCK_HELD=0
	return 0
}

# ---------------------------------------------------------------- files

# new_token: the kernel's random uuid; fallback: hexdump/od of /dev/urandom
# (busybox may have neither), then pid + time
new_token() {
	_tok=""
	_tu="$OMESH_ROOT/proc/sys/kernel/random/uuid"
	_tr="$OMESH_ROOT/dev/urandom"
	[ -r "$_tu" ] && _tok="$(tr -d '-' <"$_tu" 2>/dev/null)"
	case "$_tok" in '' | *[!0-9a-f]*) _tok="$(hexdump -n 16 -e '16/1 "%02x"' "$_tr" 2>/dev/null)" ;; esac
	case "$_tok" in '' | *[!0-9a-f]*) _tok="$(od -An -N16 -tx1 "$_tr" 2>/dev/null | tr -d ' \n')" ;; esac
	case "$_tok" in '' | *[!0-9a-f]*) _tok="$$$(date +%s)" ;; esac
	printf '%s' "$_tok"
}

# replace_file SRC DEST: DEST gets SRC's content via a temp file in DEST's
# dir + mv (atomic). An existing DEST keeps its mode.
replace_file() {
	# dot-prefixed: uci never reads it as a config package
	_rt="${2%/*}/.${2##*/}.omesh-tmp.$$"
	rm -f "$_rt"
	if [ -e "$2" ]; then
		if ! { cp -p "$2" "$_rt" && cat "$1" >"$_rt"; }; then
			rm -f "$_rt"
			return 1
		fi
	else
		cp "$1" "$_rt" || { rm -f "$_rt"; return 1; }
	fi
	mv -f "$_rt" "$2" || { rm -f "$_rt"; return 1; }
}
