# CMCC RAX3000Q factory MAC helpers.
#
# The first bytes of 0:art are erased on these units, so the factory MAC comes
# from the plain-text "mac_address" (or "mac") file in the tzparam UBIFS
# volume. The volume is mounted read-only during preinit (see
# lib/preinit/09_mount_tzparam) and the resolved MAC is cached in
# /tmp/tzparam_mac so all consumers agree on one value.
#
# Every failure path is non-fatal: an empty result makes the callers leave
# their MAC defaults unset so OpenWrt falls back to its default (random) MAC
# handling.

. /lib/functions/system.sh

# tzparam_mac_valid <mac>: canonical form, unicast, not all-zero/broadcast.
tzparam_mac_valid() {
	local mac="$1"
	local first

	[ -n "$mac" ] || return 1
	case "$mac" in
	??:??:??:??:??:??) ;;
	*) return 1 ;;
	esac
	[ -n "${mac//[0-9a-f:]/}" ] && return 1

	[ "$mac" != "00:00:00:00:00:00" ] || return 1
	[ "$mac" != "ff:ff:ff:ff:ff:ff" ] || return 1
	first="${mac%%:*}"
	[ $((0x$first & 1)) -eq 0 ] || return 1

	return 0
}

# tzparam_read_mac <dir>: print the canonical factory MAC stored under <dir>.
tzparam_read_mac() {
	local dir="$1"
	local mac_file mac

	[ -d "$dir" ] || return 1

	for mac_file in mac_address mac; do
		[ -r "$dir/$mac_file" ] || continue
		mac=$(macaddr_canonicalize "$(tr -d ' \t\r\n' < "$dir/$mac_file" 2>/dev/null)")
		if tzparam_mac_valid "$mac"; then
			echo "$mac"
			return 0
		fi
	done

	return 1
}

# tzparam_get_mac: print the factory MAC resolved during preinit. Returns
# non-zero when no valid MAC is available (caller falls back to defaults).
tzparam_get_mac() {
	local mac

	if [ -r /tmp/tzparam_mac ]; then
		mac=$(tr -d ' \t\r\n' < /tmp/tzparam_mac 2>/dev/null)
		if tzparam_mac_valid "$mac"; then
			echo "$mac"
			return 0
		fi
	fi

	tzparam_read_mac /tmp/tzparam
}
