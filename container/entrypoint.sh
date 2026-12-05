#!/usr/bin/env bash
# Container entrypoint: NAT for the client subnet in this container's netns,
# then awg-quick brings up awg0 (amneziawg-go unless the host has the module).
# awg-quick gets the full path: its default directory is /etc/amnezia/amneziawg.
set -Eeuo pipefail

VPN_SUBNET="${VPN_SUBNET:?VPN_SUBNET not set}"
CONF="/etc/amneziawg/awg0.conf"

log() { printf '[%s] %s\n' "$(date +'%F %T')" "$*"; }
add_rule() {
	local t="$1"
	shift
	iptables -t "$t" -C "$@" 2>/dev/null || iptables -t "$t" -A "$@"
}

configure_nat() {
	local iface
	iface="$(ip route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
	[[ -n "$iface" ]] || {
		log "Cannot detect egress interface"
		exit 1
	}
	add_rule nat POSTROUTING -s "$VPN_SUBNET" -o "$iface" -j MASQUERADE
	add_rule filter FORWARD -i awg0 -o "$iface" -j ACCEPT
	add_rule filter FORWARD -i "$iface" -o awg0 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
}

shutdown() {
	log "Stopping awg0"
	awg-quick down "$CONF" || true
	exit 0
}

main() {
	[[ -f "$CONF" ]] || {
		log "Missing ${CONF}"
		exit 1
	}
	configure_nat
	awg-quick up "$CONF"
	trap shutdown TERM INT
	sleep infinity &
	wait $!
}

main "$@"
