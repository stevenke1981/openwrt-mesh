# shellcheck shell=sh
# Commands: check, plan, apply, remove, confirm, rollback, rollback-wait,
# boot-guard.

ROLLBACK_DEFAULT=180
ROLLBACK_MIN=30
ROLLBACK_MAX=3600

INITD="$OMESH_ROOT/etc/init.d"

print_findings() { # [all]
	if [ "${1:-}" = all ]; then
		cat "$W/findings"
	else
		grep -v '^OK: ' "$W/findings" >&2
	fi
	return 0
}

# opts for apply/remove: sets NO_RELOAD ROLLBACK FORCE
parse_tx_opts() {
	NO_RELOAD=0
	ROLLBACK="$ROLLBACK_DEFAULT"
	FORCE=0
	_seen_rb=""
	while [ $# -gt 0 ]; do
		case "$1" in
		--no-reload) NO_RELOAD=1 ;;
		--force) FORCE=1 ;;
		--no-rollback)
			[ -z "$_seen_rb" ] || usage_error "use either --rollback-timeout or --no-rollback"
			_seen_rb=1
			ROLLBACK=0
			;;
		--rollback-timeout)
			[ -z "$_seen_rb" ] || usage_error "use either --rollback-timeout or --no-rollback"
			_seen_rb=1
			[ $# -ge 2 ] || usage_error "--rollback-timeout needs a number of seconds"
			ROLLBACK="$2"
			shift
			# no leading zero: $((0300)) is octal in ash and dash
			case "$ROLLBACK" in 0*) ROLLBACK=x ;; esac
			if ! is_uint "$ROLLBACK" || [ "$ROLLBACK" -lt "$ROLLBACK_MIN" ] || [ "$ROLLBACK" -gt "$ROLLBACK_MAX" ]; then
				usage_error "--rollback-timeout must be $ROLLBACK_MIN..$ROLLBACK_MAX seconds"
			fi
			;;
		*) usage_error "unknown option '$1'" ;;
		esac
		shift
	done
}

parse_force_only() {
	FORCE=0
	while [ $# -gt 0 ]; do
		case "$1" in
		--force) FORCE=1 ;;
		*) usage_error "unknown option '$1'" ;;
		esac
		shift
	done
}

cmd_check() {
	parse_force_only "$@"
	work_init
	plan_compute check "$FORCE"
	_rc=$?
	print_findings all
	if [ "$_rc" = 0 ]; then
		printf '%s\n' "check passed"
	fi
	return "$_rc"
}

cmd_plan() {
	parse_force_only "$@"
	work_init
	plan_compute apply "$FORCE"
	_rc=$?
	print_findings
	[ "$_rc" = 0 ] || return "$_rc"
	plan_header
	op_print "$W/ops"
	commit_list | while IFS= read -r _p; do
		printf '%s\n' "uci commit $_p"
	done
	return 0
}

plan_header() {
	_nr=0
	_ne=0
	for _x in $RADIOS; do _nr=$((_nr + 1)); done
	for _x in $ETH_PORTS; do _ne=$((_ne + 1)); done
	printf '%s\n' "# omesh plan: role $ROLE, $_nr radio(s), $_ne Ethernet port(s)"
	[ -n "$BR_SEC" ] && printf '%s\n' "# LAN bridge '$BR_NAME' is network.$BR_SEC"
	return 0
}

# commit_list: packages to commit (the ones that exist)
commit_list() {
	for _p in $CONF_PKGS; do
		[ -f "$OMESH_CONF/$_p" ] && printf '%s\n' "$_p"
	done
	return 0
}

# refuse when uci has uncommitted changes (e.g. from LuCI) for our packages
check_uncommitted() {
	_bad=0
	for _p in $(commit_list); do
		if ! _c="$(uci -q changes "$_p")"; then
			log "error: 'uci changes $_p' failed"
			_bad=1
		elif [ -n "$_c" ]; then
			log "error: $_p has uncommitted changes (see 'uci changes $_p'); commit or revert them first"
			_bad=1
		fi
	done
	return "$_bad"
}

tx_begin_common() {
	work_init
	lock_acquire 30 || die "$EX_ERR" "another omesh command is running (lock $OMESH_RUN/lock)"
	if [ -f "$PENDING_FILE" ]; then
		die "$EX_PENDING" "a previous $(pending_get op) is waiting for confirmation: run 'omesh confirm' or 'omesh rollback' first"
	fi
	check_uncommitted || exit "$EX_CONFIG"
}

# log_start: a new last-apply.log, only once the change really runs (a
# refused command keeps the log of the previous apply)
log_start() {
	OMESH_LOGFILE="$OMESH_RUN/last-apply.log"
	: >"$OMESH_LOGFILE"
	chmod 600 "$OMESH_LOGFILE"
}

# svc CMD...: init scripts and reload_config with the usual umask (omesh
# runs with 077; files they create must stay readable for daemons)
svc() {
	(
		umask 022
		"$@"
	)
}

# tx_fail BACKUP MESSAGE: undo staged and committed changes, exit EX_APPLY
tx_fail() {
	for _p in $(commit_list); do
		uci -q revert "$_p" >/dev/null 2>&1
	done
	if backup_restore "$1"; then
		pending_clear
		die "$EX_APPLY" "$2; the previous configuration was restored from backup $1"
	fi
	die "$EX_APPLY" "$2; restoring backup $1 FAILED too: run 'omesh rollback' (the pending marker is kept, so a reboot also restores it)"
}

# tx_run OP: back up, mark pending, stage, write state, commit, arm, reload
tx_run() {
	_txop="$1"
	# the key may have changed since plan_compute checked it
	if grep -q "^setkey$TAB" "$W/ops"; then
		_key="$(key_read)" || _key=""
		key_valid "$_key" || {
			_key=""
			die "$EX_CONFIG" "omesh.main.key changed while omesh was running and is not valid; nothing was changed"
		}
		_key=""
	fi
	# every refusal is behind us
	log_start
	_bk="$(backup_create)" || die "$EX_APPLY" "could not create a backup in $BACKUP_DIR; nothing was changed"
	_token="$(new_token)"
	_deadline=$(($(now) + ROLLBACK))
	pending_write "$_token" "$_bk" "$_deadline" "$_txop" || {
		rm -rf "${BACKUP_DIR:?}/$_bk"
		die "$EX_APPLY" "could not write $PENDING_FILE; nothing was changed"
	}
	# backup and marker on flash before the first change
	sync
	log "$_txop: backup $_bk, pending token $_token"
	# from here on a lost SSH session or ^C must not leave half a config
	trap '' HUP INT TERM
	if ! backup_complete "$_bk"; then
		pending_clear
		die "$EX_APPLY" "backup $_bk is missing or incomplete; nothing was changed"
	fi

	_key=""
	if grep -q "^setkey$TAB" "$W/ops"; then
		_key="$(key_read)"
	fi
	op_run "$W/ops" "$_key" || {
		_key=""
		tx_fail "$_bk" "staging the uci changes failed"
	}
	_key=""

	if [ "$_txop" = apply ]; then
		if ! { cp "$W/state.new" "$W/state.tmp" && chmod 600 "$W/state.tmp" &&
			replace_file "$W/state.tmp" "$STATE_FILE"; }; then
			tx_fail "$_bk" "writing $STATE_FILE failed"
		fi
	else
		rm -f "$STATE_FILE" || tx_fail "$_bk" "removing $STATE_FILE failed"
	fi

	for _p in $(commit_list); do
		uci commit "$_p" || tx_fail "$_bk" "uci commit $_p failed"
	done
	log "$_txop: committed"

	# arm the rollback before reloading: the reload may cut this SSH session
	if [ "$ROLLBACK" -gt 0 ]; then
		arm_rollback "$_token"
	else
		pending_clear
	fi
	# the reload can take long; a waiter or confirm must not wait for it
	lock_release
	trap '' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM

	if [ "$NO_RELOAD" = 1 ]; then
		say "not reloading (--no-reload): run 'reload_config' to activate"
	elif command -v reload_config >/dev/null 2>&1; then
		svc reload_config || log "warning: reload_config failed"
	else
		svc "$INITD/network" reload || log "warning: network reload failed"
	fi
}

# waiter_alive TOKEN [SECONDS]: a rollback-wait for TOKEN runs (its pid
# file names a live process); waits up to SECONDS for it to appear
waiter_alive() {
	_wt="${2:-0}"
	while :; do
		_wp="$(cat "$OMESH_RUN/waiter.$1" 2>/dev/null)"
		is_num "$_wp" && kill -0 "$_wp" 2>/dev/null && return 0
		[ "$_wt" -gt 0 ] || return 1
		_wt=$((_wt - 1))
		sleep 1
	done
}

arm_rollback() { # TOKEN
	if [ -x "$INITD/omesh" ]; then
		svc "$INITD/omesh" enabled >/dev/null 2>&1 ||
			log "warning: $INITD/omesh is not enabled: after a reboot before 'omesh confirm' the previous configuration is NOT restored (run '$INITD/omesh enable')"
		# rc.common's start returns 0 even when procd starts nothing:
		# trust only the waiter's own pid file
		if svc "$INITD/omesh" start >/dev/null 2>&1 && waiter_alive "$1" 5; then
			log "rollback timer armed via procd ($ROLLBACK s)"
			return 0
		fi
	fi
	log "warning: the procd rollback timer did not start; starting it in the background"
	sh "$OMESH_SELF" rollback-wait "$1" </dev/null >/dev/null 2>&1 &
	waiter_alive "$1" 5 ||
		log "warning: the rollback timer is not running: run 'omesh confirm' or 'omesh rollback' yourself"
	return 0
}

tx_report() {
	if [ "$ROLLBACK" -gt 0 ]; then
		say "Reach this node at: $REACH"
		say "Run 'omesh confirm' within $ROLLBACK seconds, or the previous configuration is restored automatically (also after a reboot)."
	else
		say "Reach this node at: $REACH"
	fi
	return 0
}

cmd_apply() {
	parse_tx_opts "$@"
	tx_begin_common
	plan_compute apply "$FORCE"
	_rc=$?
	print_findings
	[ "$_rc" = 0 ] || exit "$_rc"
	tx_run apply
	say "omesh: applied ($(grep -c "^sec$TAB" "$STATE_FILE") sections created)"
	tx_report
	return 0
}

cmd_remove() {
	parse_tx_opts "$@"
	tx_begin_common
	if [ ! -f "$STATE_FILE" ]; then
		say "nothing to remove: omesh has no state ($STATE_FILE)"
		return 0
	fi
	plan_compute remove 0
	_rc=$?
	print_findings
	[ "$_rc" = 0 ] || exit "$_rc"
	REACH="the address this node had before 'omesh apply'"
	tx_run remove
	say "omesh: removed"
	tx_report
	return 0
}

cmd_confirm() {
	[ $# -eq 0 ] || usage_error "confirm takes no options"
	work_init
	lock_acquire 120 || die "$EX_ERR" "another omesh command is running (lock $OMESH_RUN/lock)"
	if [ ! -f "$PENDING_FILE" ]; then
		die "$EX_NOBACKUP" "nothing is pending (already confirmed, or rolled back)"
	fi
	_op="$(pending_get op)"
	pending_clear
	lock_release
	log "$_op confirmed"
	[ -x "$INITD/omesh" ] && svc "$INITD/omesh" stop >/dev/null 2>&1
	say "confirmed: the new configuration stays"
	return 0
}

restart_services() {
	svc "$INITD/network" restart || log "warning: network restart failed"
	for _s in dnsmasq odhcpd; do
		[ -x "$INITD/$_s" ] && { svc "$INITD/$_s" restart || log "warning: $_s restart failed"; }
	done
	return 0
}

is_token() {
	case "$1" in
	'' | *[!0-9A-Za-z]*) return 1 ;;
	esac
	return 0
}

# pending_is TOKEN: TOKEN's apply is pending. A marker that exists but
# cannot be read counts as pending for everyone: an apply was in flight.
pending_is() {
	[ -f "$PENDING_FILE" ] || return 1
	pending_valid || return 0
	[ "$(pending_get token)" = "$1" ]
}

# backup_age NAME: "N min" since the backup was taken, if date -r works
backup_age() {
	_bt="$(date -r "$BACKUP_DIR/$1/manifest" +%s 2>/dev/null)" || return 0
	is_num "$_bt" || return 0
	printf '%s\n' " (taken $((($(now) - _bt) / 60)) min ago)"
}

# do_rollback [TOKEN [FORCE]]: restore the pending apply's backup. With
# TOKEN only while that apply is pending (an old waiter must not undo a
# newer apply). Nothing pending: only with FORCE, from the newest backup,
# after a safety backup of the current config.
# Needs no work dir; ignores signals until done.
do_rollback() {
	_want="${1:-}"
	_force="${2:-0}"
	trap '' HUP INT TERM
	trap cleanup EXIT
	if [ "$LOCK_HELD" != 1 ]; then
		while ! lock_acquire "${OMESH_LOCK_WAIT:-120}"; do
			# waiters do not give up while their apply is pending
			[ -n "$_want" ] || die "$EX_ERR" "another omesh command is running (lock $OMESH_RUN/lock)"
			pending_is "$_want" || return 0
			log "warning: the lock is still held by pid $(cat "$OMESH_RUN/lock/pid" 2>/dev/null); waiting"
		done
	fi
	if [ -n "$_want" ] && ! pending_is "$_want"; then
		log "rollback --if-pending: that apply is no longer pending; nothing to do"
		return 0
	fi
	_safety=""
	if pending_valid; then
		_bk="$(pending_get backup)"
		if ! is_backup_name "$_bk"; then
			pending_clear
			die "$EX_NOBACKUP" "the pending apply's backup '$_bk' is missing; removed the pending marker"
		fi
	elif [ -f "$PENDING_FILE" ]; then
		_bk="$(backup_newest)" || die "$EX_NOBACKUP" "the pending marker is unreadable and there is no complete backup in $BACKUP_DIR"
		log "warning: the pending marker is unreadable; restoring the newest complete backup $_bk"
	else
		_bk="$(backup_newest)" || die "$EX_NOBACKUP" "nothing is pending and there is no backup in $BACKUP_DIR"
		if [ "$_force" != 1 ]; then
			die "$EX_NOBACKUP" "nothing is pending. The newest backup is $_bk$(backup_age "$_bk"); run 'omesh rollback --force' to restore it anyway"
		fi
		_safety="$(backup_create)" || die "$EX_ERR" "could not back up the current configuration first; nothing was changed"
		sync
		say "restoring backup $_bk$(backup_age "$_bk"); the current configuration is saved as backup $_safety"
	fi
	_rrc=0
	backup_restore "$_bk" || _rrc=1
	for _p in $(commit_list); do
		uci -q revert "$_p" >/dev/null 2>&1
	done
	# restart even after a partial restore: what was restored must run
	restart_services
	if [ "$_rrc" != 0 ]; then
		die "$EX_ERR" "backup $_bk was restored only partly (see above); the pending marker is kept, so a reboot tries again"
	fi
	pending_clear
	log "rolled back to backup $_bk"
	say "rolled back to backup $_bk"
	return 0
}

cmd_rollback() {
	_tok=""
	_force=0
	while [ $# -gt 0 ]; do
		case "$1" in
		--if-pending)
			if [ $# -lt 2 ] || ! is_token "$2"; then
				usage_error "--if-pending needs a token"
			fi
			_tok="$2"
			shift
			;;
		--force) _force=1 ;;
		*) usage_error "unknown option '$1'" ;;
		esac
		shift
	done
	OMESH_LOGFILE="$OMESH_RUN/last-apply.log"
	do_rollback "$_tok" "$_force"
}

# internal: run by the procd instance (or in the background as a fallback)
cmd_rollback_wait() {
	if [ $# -ne 1 ] || ! is_token "$1"; then
		usage_error "rollback-wait needs a token"
	fi
	_tok="$1"
	trap '' HUP
	OMESH_LOGFILE="$OMESH_RUN/last-apply.log"
	pending_is "$_tok" || return 0
	# the pid file tells apply and status that this waiter runs
	if mkdir_private "$OMESH_RUN" && printf '%s\n' "$$" >"$OMESH_RUN/waiter.$_tok"; then
		# shellcheck disable=SC2034  # removed by cleanup (common.sh)
		WAITER_PIDFILE="$OMESH_RUN/waiter.$_tok"
	fi
	trap cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	_dl="$(pending_get deadline)"
	is_num "$_dl" || _dl=0
	# count down instead of comparing wall clock each time: an NTP jump
	# after apply must not fire the rollback early
	_left=$((_dl - $(now)))
	[ "$_left" -le "$ROLLBACK_MAX" ] || _left="$ROLLBACK_MAX"
	_step="${OMESH_WAIT_STEP:-1}"
	while [ "$_left" -gt 0 ]; do
		sleep "$_step"
		_left=$((_left - _step))
		pending_is "$_tok" || return 0
	done
	trap '' HUP INT TERM
	log "rollback timer expired without 'omesh confirm'"
	do_rollback "$_tok"
}

# internal: run by the init script at boot, before the network starts
cmd_boot_guard() {
	trap '' HUP INT TERM
	trap cleanup EXIT
	[ -f "$PENDING_FILE" ] || return 0
	lock_acquire 10 || log "warning: lock busy at boot; continuing"
	if pending_valid; then
		_bk="$(pending_get backup)"
		if ! is_backup_name "$_bk"; then
			pending_clear
			log "boot: removed a stale pending marker (backup '$_bk' is missing)"
			return 0
		fi
	elif ! _bk="$(backup_newest)"; then
		log "boot: the pending marker is unreadable and there is no complete backup; marker kept"
		return 0
	else
		log "boot: the pending marker is unreadable; restoring the newest complete backup $_bk"
	fi
	if backup_restore "$_bk"; then
		pending_clear
		log "boot: the device restarted before 'omesh confirm'; restored backup $_bk"
	else
		log "boot: restoring backup $_bk failed (partly restored); pending marker kept"
	fi
	return 0
}
