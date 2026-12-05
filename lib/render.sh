#!/usr/bin/env bash
# Server config, client profiles and the record of what profiles depend on.
# Needs validate_env to have run (defaults applied) and awg-data/ in place.

obfs_file() { printf '%s/obfs.env' "$(data_dir)"; }

# obfs_lines <key>… — "Key = value" for each key present in obfs.env.
obfs_lines() {
	local k v
	for k in "$@"; do
		v="$(obfs_get "$(obfs_file)" "$k")"
		[[ -n "$v" ]] && printf '%s = %s\n' "$k" "$v"
	done
	return 0
}

# Parameters both sides must share; the client adds Jc, Jmin and Jmax.
OBFS_SHARED="S1 S2 S3 S4 H1 H2 H3 H4 HeaderProtectionKey RandomTrailers"

# render_server_conf — awg0.conf on stdout.
render_server_conf() {
	local name prefix="${VPN_SUBNET#*/}"
	printf '[Interface]\nAddress = %s/%s\nListenPort = 51820\nPrivateKey = %s\nMTU = %s\n' \
		"$(server_ip)" "$prefix" "$(<"$(data_dir)/server.key")" "$VPN_MTU"
	# shellcheck disable=SC2086  # the key list is split on purpose
	obfs_lines $OBFS_SHARED
	while IFS= read -r name; do
		printf '\n[Peer]\n# %s\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s/32\n' \
			"$name" "$(peer_pub "$name")" "$(peer_psk "$name")" "$(peer_ip "$name")"
	done < <(peer_names)
}

# csv_spaced <csv> — "a, b, c".
csv_spaced() {
	local out
	out="$(csv_items "$1" | paste -sd, -)"
	printf '%s' "${out//,/, }"
}

# render_client_conf <name> — the client's profile on stdout.
render_client_conf() {
	local name="$1" allowed i var
	if [[ "$MODE" == full ]]; then
		allowed="0.0.0.0/0, ::/0"
	else
		allowed="$(csv_spaced "$VPN_ROUTES"), $VPN_SUBNET"
	fi
	printf '[Interface]\nPrivateKey = %s\nAddress = %s/32\nDNS = %s\nMTU = %s\n' \
		"$(peer_key "$name")" "$(peer_ip "$name")" "$(csv_spaced "$VPN_DNS")" "$VPN_MTU"
	# shellcheck disable=SC2086  # the key list is split on purpose
	obfs_lines Jc Jmin Jmax $OBFS_SHARED
	for i in 1 2 3 4 5; do
		var="AWG_I$i"
		[[ -n "${!var:-}" ]] && printf 'I%d = %s\n' "$i" "${!var}"
	done
	printf '\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nEndpoint = %s:%s\nAllowedIPs = %s\nPersistentKeepalive = 25\n' \
		"$(<"$(data_dir)/server.pub")" "$(peer_psk "$name")" "$VPN_ENDPOINT" "$VPN_PORT" "$allowed"
}

# conf_interface <file> — the [Interface] section of a config.
conf_interface() {
	awk '/^\[/{inside = ($0 == "[Interface]")} inside' "$1"
}

# profile_state — what every profile is built from, as KEY=value lines:
# the vpn.env values, a hash of obfs.env, and IP_<name> for each client.
profile_state() {
	local k name
	for k in MODE VPN_ENDPOINT VPN_PORT VPN_DNS VPN_ROUTES VPN_SUBNET VPN_MTU AWG_I1 AWG_I2 AWG_I3 AWG_I4 AWG_I5; do
		printf '%s=%s\n' "$k" "${!k:-}"
	done
	printf 'OBFS=%s\n' "$(sha256sum "$(obfs_file)" | cut -d' ' -f1)"
	while IFS= read -r name; do
		printf 'IP_%s=%s\n' "$name" "$(peer_ip "$name")"
	done < <(peer_names)
}

# profile_changes <old-state-file> — "all" when a shared value changed (or no
# old state exists); otherwise the clients whose address changed, one per line.
# A client that is new since the old state is not listed: its profile was
# written when it was created.
profile_changes() {
	local old="$1" line key
	local -A before=()
	[[ -f "$old" ]] || {
		echo all
		return 0
	}
	while IFS= read -r line; do
		before[${line%%=*}]="${line#*=}"
	done <"$old"
	while IFS= read -r line; do
		key="${line%%=*}"
		if [[ "$key" == IP_* ]]; then
			[[ -n "${before[$key]+x}" && "${before[$key]}" != "${line#*=}" ]] && printf '%s\n' "${key#IP_}"
		elif [[ "${before[$key]-}" != "${line#*=}" ]]; then
			echo all
			return 0
		fi
	done < <(profile_state)
	return 0
}
