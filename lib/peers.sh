#!/usr/bin/env bash
# Server and client keys, and client addresses. Each client is a device of
# a user and lives in awg-data/peers/<user>/<device>.{key,pub,psk,ip}; the
# directory is the list of clients. A client from before devices existed
# lives in awg-data/peers/<name>.* until `awgvpn mv` moves it.

data_dir() { printf '%s/awg-data' "${ROOT_DIR:?ROOT_DIR not set}"; }
peers_dir() { printf '%s/peers' "$(data_dir)"; }

# awg_tool <args…> — run awg from the image. stdin is passed only to pubkey:
# `docker run -i` reads the caller's stdin, and a script piped into a shell
# would lose its own text to genkey.
awg_tool() {
	if [[ "${1:-}" == pubkey ]]; then
		docker run --rm -i "$(image_tag)" awg "$@"
	else
		docker run --rm "$(image_tag)" awg "$@" </dev/null
	fi
}

# secure_dirs — awg-data/ and awg-data/peers/ exist with mode 700.
secure_dirs() {
	mkdir -p "$(peers_dir)"
	chmod 700 "$(data_dir)" "$(peers_dir)"
}

# write_secret <file> <value> — write a 600 file without a window where it is
# readable by others.
write_secret() {
	(
		umask 077
		printf '%s\n' "$2" >"$1"
	)
	chmod 600 "$1"
}

# server_keys_ensure — create the server key pair once.
server_keys_ensure() {
	local d key
	secure_dirs
	d="$(data_dir)"
	[[ -s "$d/server.key" && -s "$d/server.pub" ]] && return 0
	key="$(awg_tool genkey)"
	[[ -n "$key" ]] || die "awg genkey returned nothing"
	write_secret "$d/server.key" "$key"
	write_secret "$d/server.pub" "$(printf '%s' "$key" | awg_tool pubkey)"
}

server_ip() { cidr_first_host "$VPN_SUBNET"; }

peer_exists() { [[ -f "$(peers_dir)/$1.key" ]]; }

# peer_names — every client, sorted: <user>/<device>, and the name of a
# client from before devices existed.
peer_names() {
	local f
	[[ -d "$(peers_dir)" ]] || return 0
	for f in "$(peers_dir)"/*.key "$(peers_dir)"/*/*.key; do
		[[ -f "$f" ]] || continue
		f="${f#"$(peers_dir)"/}"
		printf '%s\n' "${f%.key}"
	done | LC_ALL=C sort
}

# user_peers <user> — the devices of one user as <user>/<device>, sorted.
user_peers() {
	local name
	while IFS= read -r name; do
		[[ "$name" == "$1"/* ]] && printf '%s\n' "$name"
	done < <(peer_names)
	return 0
}

peer_ip() { cat "$(peers_dir)/$1.ip"; }
peer_pub() { cat "$(peers_dir)/$1.pub"; }
peer_psk() { cat "$(peers_dir)/$1.psk"; }
peer_key() { cat "$(peers_dir)/$1.key"; }

# static_ip_of <name> — the STATIC_CLIENTS address of a name, or nothing.
static_ip_of() {
	local item
	while IFS= read -r item; do
		[[ "$(trim "${item%%=*}")" == "$1" ]] && trim "${item#*=}" && return 0
	done < <(csv_items "${STATIC_CLIENTS:-}")
	return 0
}

# static_holder_check <name> <ip> — dies when another client has the
# STATIC_CLIENTS address of <name>: two peers on one /32 cut one of them off.
static_holder_check() {
	local other
	while IFS= read -r other; do
		[[ "$other" != "$1" && "$(peer_ip "$other" 2>/dev/null)" == "$2" ]] &&
			die "STATIC_CLIENTS gives $2 to '$1', but '$other' has it — ./awgvpn revoke $other, then ./awgvpn add $other"
	done < <(peer_names)
	return 0
}

# client_ip_ok <ip> — a client address in VPN_SUBNET: above the server's,
# not the broadcast.
client_ip_ok() {
	local n
	valid_ipv4 "${1:-}" || return 1
	n="$(ip_to_int "$1")"
	((n > $(ip_to_int "$(cidr_first_host "$VPN_SUBNET")") && n <= $(ip_to_int "$(cidr_last_host "$VPN_SUBNET")")))
}

# peer_next_ip <name> — the address for a client: its STATIC_CLIENTS entry,
# else the lowest free host after the server's that no other client has and
# no STATIC_CLIENTS entry reserves for another name.
peer_next_ip() {
	local name="$1" ip item n first last other
	local -A taken=()
	ip="$(static_ip_of "$name")"
	if [[ -n "$ip" ]]; then
		static_holder_check "$name" "$ip"
		printf '%s' "$ip"
		return 0
	fi
	while IFS= read -r other; do
		[[ "$other" == "$name" ]] && continue
		ip="$(peer_ip "$other" 2>/dev/null)" || continue
		[[ -n "$ip" ]] && taken[$ip]=1
	done < <(peer_names)
	while IFS= read -r item; do
		[[ "$(trim "${item%%=*}")" == "$name" ]] || taken[$(trim "${item#*=}")]=1
	done < <(csv_items "${STATIC_CLIENTS:-}")
	first="$(ip_to_int "$(cidr_first_host "$VPN_SUBNET")")"
	last="$(ip_to_int "$(cidr_last_host "$VPN_SUBNET")")"
	for ((n = first + 1; n <= last; n++)); do
		ip="$(int_to_ip "$n")"
		[[ -z "${taken[$ip]+x}" ]] && printf '%s' "$ip" && return 0
	done
	die "no free IP in VPN_SUBNET $VPN_SUBNET for '$name'"
}

# peer_write_keys <name> — new key, public key and preshared key.
peer_write_keys() {
	local name="$1" d key pub psk
	d="$(peers_dir)"
	key="$(awg_tool genkey)"
	pub="$(printf '%s' "$key" | awg_tool pubkey)"
	psk="$(awg_tool genpsk)"
	[[ -n "$key" && -n "$pub" && -n "$psk" ]] || die "awg returned an empty key for '$name'"
	write_secret "$d/$name.key" "$key"
	write_secret "$d/$name.pub" "$pub"
	write_secret "$d/$name.psk" "$psk"
}

# peer_create <name> — a new client with keys and an address.
peer_create() {
	local name="$1" ip
	valid_peer "$name" || die "invalid client '$name' — use user/device ($NAME_RULE)"
	peer_exists "$name" && die "client '$name' exists"
	secure_dirs
	mkdir -p "$(peers_dir)/${name%/*}"
	chmod 700 "$(peers_dir)/${name%/*}"
	ip="$(peer_next_ip "$name")" || exit 1
	peer_write_keys "$name"
	write_secret "$(peers_dir)/$name.ip" "$ip"
}

# peer_rekey <name> — new keys, same address; the old keys stop working once
# the server config is applied.
peer_rekey() {
	peer_exists "$1" || die "unknown client: $1"
	peer_write_keys "$1"
}

peer_delete() {
	local f
	for f in key pub psk ip; do
		rm -f "$(peers_dir)/$1.$f"
	done
	# The user's directory goes with its last device.
	[[ "$1" != */* ]] || rmdir "$(peers_dir)/${1%/*}" 2>/dev/null || true
}
