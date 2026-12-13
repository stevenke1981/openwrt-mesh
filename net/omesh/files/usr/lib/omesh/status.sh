# shellcheck shell=sh
# omesh status: never fails hard.

cmd_status() {
	[ $# -eq 0 ] || usage_error "status takes no options"
	if [ -f "$PENDING_FILE" ]; then
		_dl="$(pending_get deadline)"
		is_uint "$_dl" || _dl=0
		_left=$((_dl - $(now)))
		[ "$_left" -ge 0 ] || _left=0
		printf '%s\n' "pending: $(pending_get op) waiting for 'omesh confirm' (rollback in about ${_left} s, backup $(pending_get backup))"
	else
		printf '%s\n' "pending: none"
	fi
	if [ -f "$STATE_FILE" ]; then
		printf '%s\n' "configured by omesh:"
		grep "^sec$TAB" "$STATE_FILE" | cut -f 2,3 | tr '\t' '.' | sed 's/^/  /'
	else
		printf '%s\n' "configured by omesh: nothing"
	fi
	if command -v batctl >/dev/null 2>&1; then
		printf '%s\n' "batman-adv interfaces (batctl if):"
		batctl if 2>&1 | sed 's/^/  /'
		printf '%s\n' "batman-adv neighbours (batctl n):"
		batctl n 2>&1 | sed 's/^/  /' || true
	else
		printf '%s\n' "batctl: not installed"
	fi
	if command -v iw >/dev/null 2>&1; then
		printf '%s\n' "802.11s mesh interfaces (iw dev):"
		iw dev 2>/dev/null | awk '
			$1 == "Interface" { ifc = $2 }
			$1 == "type" && $2 == "mesh" { print "  " ifc; n++ }
			END { if (!n) print "  (none)" }'
	fi
	return 0
}
