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
	OMESH_LOGFILE="$OMESH_RUN/last-apply.log"
	: >"$OMESH_LOGFILE"
	chmod 600 "$OMESH_LOGFILE"
	if [ -f "$PENDING_FILE" ]; then
		die "$EX_PENDING" "a previous $(pending_get op) is waiting for confirmation: run 'omesh confirm' or 'omesh rollback' first"
	fi
	check_uncommitted || exit "$EX_CONFIG"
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
	_bk="$(backup_create)" || die "$EX_APPLY" "could not create a backup in $BACKUP_DIR; nothing was changed"
	_token="$(new_token)"
	_deadline=$(($(now) + ROLLBACK))
	pending_write "$_token" "$_bk" "$_deadline" "$_txop" || {
		rm -rf "${BACKUP_DIR:?}/$_bk"
		die "$EX_APPLY" "could not write $PENDING_FILE; nothing was changed"
	}
	log "$_txop: backup $_bk, pending token $_token"
	# from here on a lost SSH session or ^C must not leave half a config
	trap '' HUP INT TERM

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
	trap '' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM

	if [ "$NO_RELOAD" = 1 ]; then
		say "not reloading (--no-reload): run 'reload_config' to activate"
	elif command -v reload_config >/dev/null 2>&1; then
		reload_config || log "warning: reload_config failed"
	else
		"$INITD/network" reload || log "warning: network reload failed"
	fi
}

arm_rollback() { # TOKEN
	if [ -x "$INITD/omesh" ] && "$INITD/omesh" start >/dev/null 2>&1; then
		log "rollback timer armed via procd ($ROLLBACK s)"
		return 0
	fi
	log "warning: could not start the procd rollback timer; starting it in the background"
	sh "$OMESH_SELF" rollback-wait "$1" </dev/null >/dev/null 2>&1 &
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
	[ -x "$INITD/omesh" ] && "$INITD/omesh" stop >/dev/null 2>&1
	say "confirmed: the new configuration stays"
	return 0
}

restart_services() {
	"$INITD/network" restart || log "warning: network restart failed"
	for _s in dnsmasq odhcpd; do
		[ -x "$INITD/$_s" ] && { "$INITD/$_s" restart || log "warning: $_s restart failed"; }
	done
	return 0
}

# do_rollback [TOKEN]: with TOKEN only if that apply is still pending
do_rollback() {
	_want="${1:-}"
	lock_acquire 120 || die "$EX_ERR" "another omesh command is running (lock $OMESH_RUN/lock)"
	_ptok="$(pending_get token)"
	if [ -n "$_want" ] && [ "$_ptok" != "$_want" ]; then
		log "rollback --if-pending: that apply is no longer pending; nothing to do"
		return 0
	fi
	if [ -n "$_ptok" ]; then
		_bk="$(pending_get backup)"
		if ! is_backup_name "$_bk"; then
			pending_clear
			die "$EX_NOBACKUP" "the pending apply's backup '$_bk' is missing; removed the pending marker"
		fi
	else
		_bk="$(backup_newest)" || die "$EX_NOBACKUP" "no backup in $BACKUP_DIR"
	fi
	backup_restore "$_bk" || die "$EX_ERR" "restoring backup $_bk failed"
	for _p in $(commit_list); do
		uci -q revert "$_p" >/dev/null 2>&1
	done
	pending_clear
	log "rolled back to backup $_bk"
	restart_services
	say "rolled back to backup $_bk"
	return 0
}

cmd_rollback() {
	_tok=""
	while [ $# -gt 0 ]; do
		case "$1" in
		--if-pending)
			[ $# -ge 2 ] && [ -n "$2" ] || usage_error "--if-pending needs a token"
			_tok="$2"
			shift
			;;
		*) usage_error "unknown option '$1'" ;;
		esac
		shift
	done
	work_init
	OMESH_LOGFILE="$OMESH_RUN/last-apply.log"
	trap '' HUP
	do_rollback "$_tok"
}

# internal: run by the procd instance (or in the background as a fallback)
cmd_rollback_wait() {
	[ $# -eq 1 ] && [ -n "$1" ] || usage_error "rollback-wait needs a token"
	_tok="$1"
	trap '' HUP
	OMESH_LOGFILE="$OMESH_RUN/last-apply.log"
	[ "$(pending_get token)" = "$_tok" ] || return 0
	_dl="$(pending_get deadline)"
	is_uint "$_dl" || _dl=0
	# count down instead of comparing wall clock each time: an NTP jump
	# after apply must not fire the rollback early
	_left=$((_dl - $(now)))
	[ "$_left" -le "$ROLLBACK_MAX" ] || _left="$ROLLBACK_MAX"
	_step="${OMESH_WAIT_STEP:-1}"
	while [ "$_left" -gt 0 ]; do
		sleep "$_step"
		_left=$((_left - _step))
		[ "$(pending_get token)" = "$_tok" ] || return 0
	done
	log "rollback timer expired without 'omesh confirm'"
	work_init
	trap '' HUP
	do_rollback "$_tok"
}

# internal: run by the init script at boot, before the network starts
cmd_boot_guard() {
	work_init
	lock_acquire 10 || log "warning: lock busy at boot; continuing"
	[ -f "$PENDING_FILE" ] || return 0
	_bk="$(pending_get backup)"
	if is_backup_name "$_bk"; then
		if backup_restore "$_bk"; then
			pending_clear
			log "boot: the device restarted before 'omesh confirm'; restored backup $_bk"
		else
			log "boot: restoring backup $_bk failed; pending marker kept"
		fi
	else
		pending_clear
		log "boot: removed a stale pending marker (backup '$_bk' is missing)"
	fi
	return 0
}
