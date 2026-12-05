#!/usr/bin/env bash
# Shared helpers: logging, vpn.env loading and validation, CIDR and name checks.
# Sourced by awgvpn and its libraries; safe under `set -Eeuo pipefail`.
# Taken from ovpn-installer and owned here from now on.

log() { printf '[%s] %s\n' "$(date +'%F %T')" "$*" >&2; }

# color_init — set C_BOLD C_OK C_WARN C_FAIL C_DIM C_RESET to ANSI codes when
# stdout is a terminal, and to nothing otherwise: in a pipe, a file, under
# NO_COLOR or TERM=dumb the output stays plain text for grep and scripts.
# shellcheck disable=SC2034  # used by the output code in doctor.sh and suggest.sh
color_init() {
	if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != dumb ]]; then
		C_BOLD=$'\e[1m' C_OK=$'\e[32m' C_WARN=$'\e[33m' C_FAIL=$'\e[31m' C_DIM=$'\e[2m' C_RESET=$'\e[0m'
	else
		C_BOLD="" C_OK="" C_WARN="" C_FAIL="" C_DIM="" C_RESET=""
	fi
}
color_init

die() {
	log "$*"
	exit 1
}

trim() {
	local v="$1"
	v="${v#"${v%%[![:space:]]*}"}"
	v="${v%"${v##*[![:space:]]}"}"
	printf '%s' "$v"
}

# csv_items <csv> — one trimmed, non-empty item per line.
csv_items() {
	local items item
	IFS=',' read -r -a items <<<"${1:-}"
	for item in "${items[@]}"; do
		item="$(trim "$item")"
		[[ -n "$item" ]] && printf '%s\n' "$item"
	done
	return 0
}

# valid_name <name> — exit 0 when the client name is safe to put in a shell
# string and a path: letters, digits . _ -, not "." or "..", not starting with
# "-" (it would read as an option).
valid_name() {
	[[ "${1:-}" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
	[[ "$1" != "." && "$1" != ".." && "$1" != -* ]]
}

# The rule valid_name enforces, for error messages.
NAME_RULE="allowed: A-Z a-z 0-9 . _ -, not '.' or '..', not starting with -"

# valid_peer <user>/<device> — exit 0 for a client id: two valid names joined
# by one slash. Each device of a user is its own peer: its own key and IP.
valid_peer() {
	[[ "${1:-}" == */* ]] || return 1
	valid_name "${1%%/*}" && valid_name "${1#*/}"
}

# users_file_path — USERS_FILE as a path; relative paths are relative to
# ROOT_DIR, where vpn.env lives.
users_file_path() {
	local f="${USERS_FILE:-}"
	[[ -z "$f" || "$f" == /* ]] || f="${ROOT_DIR:?ROOT_DIR not set}/$f"
	printf '%s' "$f"
}

# users_file_names <file> — the names in a users file as "<line>\t<name>":
# blank lines and # lines skipped, spaces trimmed, a UTF-8 BOM dropped.
users_file_names() {
	local line n=0 bom=$'\xef\xbb\xbf'
	while IFS= read -r line || [[ -n "$line" ]]; do
		n=$((n + 1))
		((n > 1)) || line="${line#"$bom"}"
		line="${line#"${line%%[![:space:]]*}"}"
		line="${line%"${line##*[![:space:]]}"}"
		[[ -z "$line" || "$line" == \#* ]] && continue
		printf '%d\t%s\n' "$n" "$line"
	done <"$1"
}

# users_file_errors <file> — one line per bad name, "<file>:<line>: '<name>'".
users_file_errors() {
	local n name label="${1##*/}"
	while IFS=$'\t' read -r n name; do
		if [[ "$name" == *[[:space:]]#* ]]; then
			printf "%s:%s: '%s' (no comment after a name: put it on its own line)\n" "$label" "$n" "$name"
		elif [[ "$name" == *[[:space:]]* ]]; then
			printf "%s:%s: '%s' (one name per line)\n" "$label" "$n" "$name"
		elif ! valid_name "$name"; then
			printf "%s:%s: '%s'\n" "$label" "$n" "$name"
		fi
	done < <(users_file_names "$1")
}

# names_die <error…> — stop with every bad name in one message.
names_die() {
	local msg
	msg="$(printf '%s; ' "$@")"
	die "Invalid client names, nothing was issued ($NAME_RULE): ${msg%; }"
}

# users_check — every name in USERS and USERS_FILE is valid; all bad names are
# reported at once before anything is issued.
users_check() {
	local errs=() u f words=()
	read -r -a words <<<"${USERS:-}"
	for u in "${words[@]+"${words[@]}"}"; do
		valid_name "$u" || errs+=("USERS: '$u'")
	done
	f="$(users_file_path)"
	if [[ -n "$f" ]]; then
		[[ -f "$f" && -r "$f" ]] || die "USERS_FILE not found or not readable: $f"
		mapfile -t -O "${#errs[@]}" errs < <(users_file_errors "$f")
	fi
	((${#errs[@]} == 0)) || names_die "${errs[@]}"
}

# config_users — the names of USERS, then of USERS_FILE, one per line, each
# once. Call after users_check.
config_users() {
	local f name words=()
	local -A seen=()
	read -r -a words <<<"${USERS:-}"
	f="$(users_file_path)"
	while IFS= read -r name; do
		[[ -n "$name" && -z "${seen[$name]+x}" ]] || continue
		seen[$name]=1
		printf '%s\n' "$name"
	done < <(
		printf '%s\n' "${words[@]+"${words[@]}"}"
		if [[ -n "$f" ]]; then users_file_names "$f" | cut -f2; fi
	)
}

# AWGVPN_DEFAULT_DEVICES — DEVICES when vpn.env leaves it empty.
AWGVPN_DEFAULT_DEVICES="android,windows,linux"

# config_peers — <user>/<device> for every user of config_users and every
# device of DEVICES, one per line.
config_peers() {
	local user device
	while IFS= read -r user; do
		while IFS= read -r device; do
			printf '%s/%s\n' "$user" "$device"
		done < <(csv_items "${DEVICES:-$AWGVPN_DEFAULT_DEVICES}")
	done < <(config_users)
}

# valid_ipv4 <ip> — dotted quad, every octet 0-255, no leading zeros.
valid_ipv4() {
	local ip="${1:-}" octet
	[[ "$ip" =~ ^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$ ]] || return 1
	local IFS=.
	for octet in $ip; do
		((10#$octet <= 255)) || return 1
	done
}

# valid_cidr <a.b.c.d/n> — IPv4 address and prefix 0-32 without leading zeros.
valid_cidr() {
	local cidr="${1:-}" prefix
	[[ "$cidr" == */* ]] || return 1
	prefix="${cidr#*/}"
	[[ "$prefix" =~ ^(0|[1-9][0-9]?)$ ]] || return 1
	((prefix <= 32)) || return 1
	valid_ipv4 "${cidr%/*}"
}

# ip_to_int <ip> / int_to_ip <n> — dotted quad <-> unsigned 32-bit integer.
ip_to_int() {
	local a b c d
	IFS=. read -r a b c d <<<"$1"
	printf '%d' $(((10#$a << 24) | (10#$b << 16) | (10#$c << 8) | 10#$d))
}
int_to_ip() {
	local n="$1"
	printf '%d.%d.%d.%d' $(((n >> 24) & 255)) $(((n >> 16) & 255)) $(((n >> 8) & 255)) $((n & 255))
}

# cidr_mask <prefix> — the netmask as an integer.
cidr_mask() {
	local p="$1"
	if ((p == 0)); then printf 0; else printf '%d' $(((0xFFFFFFFF << (32 - p)) & 0xFFFFFFFF)); fi
}

# cidr_network <cidr> — the network address ("10.30.0.5/24" gives "10.30.0.0");
# non-zero on a bad CIDR.
cidr_network() {
	local cidr="${1:-}"
	valid_cidr "$cidr" || return 1
	int_to_ip $(($(ip_to_int "${cidr%/*}") & $(cidr_mask "${cidr#*/}")))
}

# cidr_first_host <cidr> / cidr_last_host <cidr> — the first and last usable
# host address (network + 1, broadcast - 1).
cidr_first_host() {
	int_to_ip $(($(ip_to_int "$(cidr_network "$1")") + 1))
}
cidr_last_host() {
	local mask
	mask="$(cidr_mask "${1#*/}")"
	int_to_ip $((($(ip_to_int "$(cidr_network "$1")") | (~mask & 0xFFFFFFFF)) - 1))
}

# ip_in_cidr <ip> <cidr> — exit 0 when the address is inside the network.
ip_in_cidr() {
	local mask
	mask="$(cidr_mask "${2#*/}")"
	((($(ip_to_int "$1") & mask) == ($(ip_to_int "${2%/*}") & mask)))
}

# cidr_check_network <name> <cidr> — dies when the address has host bits set.
cidr_check_network() {
	local name="$1" cidr="$2" net
	net="$(cidr_network "$cidr")"
	[[ "${cidr%/*}" == "$net" ]] ||
		die "$name '$cidr' has host bits set — use the network address: $net/${cidr#*/}"
}

# The keys of vpn.env. load_env sets these and no other, so a line such as
# CONTAINER=… or PATH=… cannot change the script's own variables.
AWGVPN_CONFIG_KEYS=" MODE VPN_ENDPOINT VPN_PORT VPN_SUBNET VPN_ROUTES VPN_DNS VPN_MTU AMNEZIAWG_GO_VERSION AMNEZIAWG_TOOLS_VERSION USERS USERS_FILE DEVICES STATIC_CLIENTS AWG_I1 AWG_I2 AWG_I3 AWG_I4 AWG_I5 "

# load_env <file> — export each known KEY=value of vpn.env (see
# AWGVPN_CONFIG_KEYS); an unknown key is skipped with a warning. The file is
# data, not shell: parsed line by line, as Docker Compose reads it. Values are
# literal: one pair of matching outer quotes is stripped, nothing is expanded.
load_env() {
	local file="$1" line key value n=0
	[[ -f "$file" ]] || die "$file not found"
	[[ "$(<"$file")" != *$'\r'* ]] || die "vpn.env has CRLF line endings — run: sed -i 's/\r\$//' $file"
	while IFS= read -r line || [[ -n "$line" ]]; do
		n=$((n + 1))
		line="$(trim "$line")"
		[[ -z "$line" || "$line" == \#* ]] && continue
		[[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || die "$file line $n: expected KEY=value"
		key="${BASH_REMATCH[1]}"
		value="$(trim "${BASH_REMATCH[2]}")"
		if [[ "$AWGVPN_CONFIG_KEYS" != *" $key "* ]]; then
			log "warn: $file line $n: unknown key $key, ignored"
			continue
		fi
		if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then value="${BASH_REMATCH[1]}"; fi
		export "$key=$value"
	done <"$file"
}

# set_env_key <key> <value> <file> — replace KEY=… in place, or append it.
set_env_key() {
	local key="$1" value="$2" file="$3" tmp line found=0
	tmp="$(mktemp "${file}.XXXXXX")"
	while IFS= read -r line || [[ -n "$line" ]]; do
		if [[ "$line" =~ ^[[:space:]]*${key}= ]]; then
			printf '%s=%s\n' "$key" "$value"
			found=1
		else
			printf '%s\n' "$line"
		fi
	done <"$file" >"$tmp"
	((found)) || printf '%s=%s\n' "$key" "$value" >>"$tmp"
	chmod --reference="$file" "$tmp" 2>/dev/null || true
	mv "$tmp" "$file"
}

# static_clients_check — every STATIC_CLIENTS entry is name=IPv4 with a valid
# name and a usable host address of VPN_SUBNET other than the server's (the
# first host); no two entries share an address. Dies naming the entry.
static_clients_check() {
	local item name ip n first last
	local -A seen=()
	first="$(ip_to_int "$(cidr_first_host "$VPN_SUBNET")")"
	last="$(ip_to_int "$(cidr_last_host "$VPN_SUBNET")")"
	while IFS= read -r item; do
		[[ "$item" == *=* ]] || die "STATIC_CLIENTS item '$item' must be user/device=IPv4"
		name="$(trim "${item%%=*}")"
		ip="$(trim "${item#*=}")"
		valid_peer "$name" || die "STATIC_CLIENTS needs user/device=IPv4, got '$name'"
		valid_ipv4 "$ip" || die "STATIC_CLIENTS has an invalid IP: '$name=$ip'"
		n="$(ip_to_int "$ip")"
		((n > first && n <= last)) ||
			die "STATIC_CLIENTS '$name=$ip' is not a client address of $VPN_SUBNET (the first host is the server)"
		[[ -z "${seen[$ip]+x}" ]] || die "STATIC_CLIENTS gives $ip to both '${seen[$ip]}' and '$name'"
		seen[$ip]="$name"
	done < <(csv_items "${STATIC_CLIENTS:-}")
}

# validate_env — checks the loaded configuration, applies defaults, exports
# them. Dies with one message for the first failure.
validate_env() {
	local item i var

	case "${MODE:-}" in
	full | internal) ;;
	*) die "MODE must be 'full' or 'internal', got '${MODE:-}'" ;;
	esac

	for var in AMNEZIAWG_GO_VERSION AMNEZIAWG_TOOLS_VERSION; do
		[[ "${!var:-}" =~ ^v[0-9][0-9A-Za-z._-]*$ ]] ||
			die "$var must be a release tag like v3.1.20261116, got '${!var:-}'"
	done

	[[ -n "${VPN_ENDPOINT:-}" ]] || die "VPN_ENDPOINT is required"
	[[ "$VPN_ENDPOINT" =~ ^[A-Za-z0-9.:_-]+$ ]] || die "VPN_ENDPOINT has invalid characters: '$VPN_ENDPOINT'"

	if ! [[ "${VPN_PORT:-}" =~ ^[0-9]{1,5}$ ]] || ((10#$VPN_PORT < 1 || 10#$VPN_PORT > 65535)); then
		die "VPN_PORT must be 1-65535, got '${VPN_PORT:-}' (./awgvpn suggest proposes one)"
	fi

	valid_cidr "${VPN_SUBNET:-}" || die "VPN_SUBNET is not a valid IPv4 CIDR: '${VPN_SUBNET:-}'"
	((${VPN_SUBNET#*/} >= 16 && ${VPN_SUBNET#*/} <= 30)) ||
		die "VPN_SUBNET prefix must be /16 to /30, got '$VPN_SUBNET'"
	cidr_check_network VPN_SUBNET "$VPN_SUBNET"

	[[ -n "${VPN_MTU:-}" ]] || VPN_MTU=1280
	# 1388 = 1500 - 80 (IPv6 + UDP + WireGuard headers) - 32 (the largest S4):
	# a full transport packet still fits a 1500-byte path unfragmented.
	if ! [[ "$VPN_MTU" =~ ^[0-9]{4}$ ]] || ((10#$VPN_MTU < 1280 || 10#$VPN_MTU > 1388)); then
		die "VPN_MTU must be 1280-1388, got '$VPN_MTU'"
	fi

	if [[ "$MODE" == "full" ]]; then
		[[ -n "$(csv_items "${VPN_DNS:-}")" ]] || VPN_DNS="1.1.1.1,8.8.8.8"
	else
		[[ -n "$(csv_items "${VPN_ROUTES:-}")" ]] || die "MODE=internal needs VPN_ROUTES (comma-separated CIDRs)"
		[[ -n "$(csv_items "${VPN_DNS:-}")" ]] || die "MODE=internal needs VPN_DNS (comma-separated IPs)"
		while IFS= read -r item; do
			valid_cidr "$item" || die "VPN_ROUTES has an invalid CIDR: '$item'"
			cidr_check_network "VPN_ROUTES entry" "$item"
			((${item#*/} != 0)) || die "VPN_ROUTES contains '$item' — the default route 0.0.0.0/0 is not allowed in MODE=internal; use MODE=full for all traffic"
			# The client's own subnet inside a route: the server would send replies
			# for that route into the tunnel, and the devices would not reach it.
			! cidr_overlap "$VPN_SUBNET" "$item" ||
				die "VPN_SUBNET $VPN_SUBNET overlaps VPN_ROUTES $item — pick a VPN_SUBNET outside the internal networks"
		done < <(csv_items "$VPN_ROUTES")
	fi
	while IFS= read -r item; do
		valid_ipv4 "$item" || die "VPN_DNS has an invalid IP: '$item'"
	done < <(csv_items "${VPN_DNS:-}")

	[[ -n "$(csv_items "${DEVICES:-}")" ]] || DEVICES="$AWGVPN_DEFAULT_DEVICES"
	while IFS= read -r item; do
		valid_name "$item" || die "DEVICES has an invalid device name: '$item' ($NAME_RULE)"
	done < <(csv_items "$DEVICES")

	static_clients_check

	for i in 1 2 3 4 5; do
		var="AWG_I$i"
		[[ "${!var:-}" != *[$'\n\r']* ]] || die "$var must be one line"
	done

	export MODE AMNEZIAWG_GO_VERSION AMNEZIAWG_TOOLS_VERSION VPN_ENDPOINT VPN_PORT \
		VPN_SUBNET VPN_MTU VPN_DNS DEVICES
	[[ -z "${VPN_ROUTES+x}" ]] || export VPN_ROUTES
}

# image_tag — the local image for the versions in vpn.env.
image_tag() {
	printf 'local/amneziawg:%s-%s' "${AMNEZIAWG_GO_VERSION:?AMNEZIAWG_GO_VERSION not set}" \
		"${AMNEZIAWG_TOOLS_VERSION:?AMNEZIAWG_TOOLS_VERSION not set}"
}
