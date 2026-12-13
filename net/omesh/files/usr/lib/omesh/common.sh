# shellcheck shell=sh disable=SC2034  # EX_* are used by the files that source this
# omesh shared helpers. Sourced by /usr/sbin/omesh and lib modules.
# Runs under busybox ash on OpenWrt; keep to POSIX sh (no arrays, no [[ ]],
# no local -a, no $'..'). `local` is allowed: busybox ash, dash and bash have it.

# Prefix for every absolute path we touch, so host tests can run in a temp root.
OMESH_ROOT="${OMESH_ROOT:-}"
OMESH_LIB="${OMESH_LIB:-$OMESH_ROOT/usr/lib/omesh}"
OMESH_STATE="${OMESH_STATE:-$OMESH_ROOT/etc/omesh}"   # backups (persistent)
OMESH_RUN="${OMESH_RUN:-$OMESH_ROOT/tmp/omesh}"       # runtime state (tmpfs)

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

log() {
	echo "omesh: $*" >&2
	command -v logger >/dev/null 2>&1 && logger -t omesh -- "$*" 2>/dev/null
	return 0
}

debug() {
	[ "$OMESH_VERBOSE" = 1 ] && echo "omesh[debug]: $*" >&2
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
