#!/usr/bin/env bash
# awgvpn suggest — vpn.env values for this host, and the OpenVPN neighbour.
# The neighbour is an OpenVPN server in Docker on this host: any container
# whose name starts with "openvpn", such as the one ovpn-installer runs. Its subnet
# lives only inside its container, never in the host routes, so it is asked
# for explicitly. Everything here only reads the neighbour.

AWGVPN_PLACEHOLDER_ENDPOINT="YOUR_SERVER_PUBLIC_IP_OR_DNS"
SUBNET_CANDIDATES="10.30.0.0/24 10.31.0.0/24 10.250.1.0/24 172.30.251.0/24 192.168.251.0/24"

# detect_public_ip — this host's public IPv4; tests override this.
detect_public_ip() { curl -4fsS --max-time 10 ident.me; }

# neighbour_names — OpenVPN containers on this host, one per line.
neighbour_names() {
	docker ps -a --format '{{.Names}}' 2>/dev/null | grep -E '^openvpn' || true
}

# neighbour_subnets — the client subnet of each neighbour: VPN_SUBNET from its
# environment, or 10.20.0.0/24 (the ovpn-installer default) when it sets none.
neighbour_subnets() {
	local name s
	while IFS= read -r name; do
		[[ -n "$name" ]] || continue
		s="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$name" 2>/dev/null |
			sed -n 's/^VPN_SUBNET=//p' | head -n1)"
		printf '%s\n' "${s:-10.20.0.0/24}"
	done < <(neighbour_names)
}

# neighbour_ports — host ports the neighbours publish, one per line.
neighbour_ports() {
	local name
	while IFS= read -r name; do
		[[ -n "$name" ]] || continue
		docker port "$name" 2>/dev/null | sed -n 's/.*:\([0-9][0-9]*\)$/\1/p'
	done < <(neighbour_names) | sort -u
}

# port_in_use <port> — a UDP socket on this host listens on the port.
port_in_use() {
	ss -Hlun 2>/dev/null | awk -v p="$1" '{ n = split($4, a, ":"); if (a[n] == p) found = 1 } END { exit !found }'
}

# suggest_port — a random free UDP port in 20000-60000, not a neighbour's.
# 51820, the WireGuard default that scanners try first, is outside the range.
suggest_port() {
	local p taken
	taken=" $(neighbour_ports | tr '\n' ' ') "
	for _ in $(seq 1 200); do
		p="$(rand_between 20000 60000)"
		[[ "$taken" == *" $p "* ]] && continue
		port_in_use "$p" && continue
		printf '%s' "$p"
		return 0
	done
	die "no free UDP port found in 20000-60000"
}

# suggest_host_routes — destinations of the host routing table.
suggest_host_routes() {
	ip route 2>/dev/null | awk '$1 ~ /\// { print $1 }'
}

# cidr_overlap <cidr> <cidr> — exit 0 when the two networks share addresses.
cidr_overlap() {
	local a="$1" b="$2" pa pb mask
	valid_cidr "$a" && valid_cidr "$b" || return 1
	pa="${a#*/}" pb="${b#*/}"
	mask="$(cidr_mask $((pa < pb ? pa : pb)))"
	((($(ip_to_int "${a%/*}") & mask) == ($(ip_to_int "${b%/*}") & mask)))
}

# suggest_subnet — the first candidate that overlaps neither a host route nor
# a neighbour's subnet.
suggest_subnet() {
	local cand r busy
	busy="$(
		suggest_host_routes
		neighbour_subnets
	)"
	for cand in $SUBNET_CANDIDATES; do
		while IFS= read -r r; do
			[[ -n "$r" ]] && cidr_overlap "$cand" "$r" && continue 2
		done <<<"$busy"
		printf '%s' "$cand"
		return 0
	done
	die "every candidate subnet overlaps a host route or an OpenVPN subnet — set VPN_SUBNET by hand"
}

# suggest_routes — private networks in the host routing table, for internal
# mode; container bridges and tunnels left out.
suggest_routes() {
	ip route 2>/dev/null | awk '
		$1 == "default" || $1 !~ /\// || $1 ~ /^(169\.254|127)\./ { next }
		{ dev = ""; for (i = 1; i < NF; i++) if ($i == "dev") dev = $(i + 1) }
		dev ~ /^(docker|br-|veth|tun|tap|wg|awg|ovpn)/ { next }
		$1 ~ /^(10\.|172\.(1[6-9]|2[0-9]|3[0-1])\.|192\.168\.)/ { print $1 }
	' | sort -u
}

# suggest_dns — IPv4 nameservers of this host, loopback excluded.
suggest_dns() {
	local f key ns
	for f in /etc/resolv.conf /run/systemd/resolve/resolv.conf; do
		[[ -f "$f" ]] || continue
		while read -r key ns _; do
			[[ "$key" == nameserver ]] && valid_ipv4 "$ns" && [[ "$ns" != 127.* ]] && printf '%s\n' "$ns"
		done <"$f"
	done | sort -u
}

# env_fill_empty <file> — fill what install needs and the user left empty:
# VPN_ENDPOINT while it is empty or the placeholder, VPN_PORT, VPN_SUBNET.
# Never overwrites a value that is set. Updates the file and this shell.
env_fill_empty() {
	local file="$1" v
	if [[ -z "${VPN_ENDPOINT:-}" || "$VPN_ENDPOINT" == "$AWGVPN_PLACEHOLDER_ENDPOINT" ]]; then
		v="$(detect_public_ip || true)"
		# A captive portal answers with a page, not an address.
		valid_ipv4 "$v" || die "Cannot detect the public IP — set VPN_ENDPOINT in $file"
		set_env_key VPN_ENDPOINT "$v" "$file"
		export VPN_ENDPOINT="$v"
		log "VPN_ENDPOINT=$v"
	fi
	if [[ -z "${VPN_PORT:-}" ]]; then
		v="$(suggest_port)"
		set_env_key VPN_PORT "$v" "$file"
		export VPN_PORT="$v"
		log "VPN_PORT=$v — open UDP $v in the cloud firewall"
	fi
	if [[ -z "${VPN_SUBNET:-}" ]]; then
		v="$(suggest_subnet)"
		set_env_key VPN_SUBNET "$v" "$file"
		export VPN_SUBNET="$v"
		log "VPN_SUBNET=$v"
	fi
}

# cmd_suggest [--write] — print proposed values; --write stores VPN_ENDPOINT,
# VPN_PORT and VPN_SUBNET where vpn.env leaves them empty.
cmd_suggest() {
	local write=0 env="$ROOT_DIR/vpn.env" names subnets ports routes dns
	[[ "${1:-}" == --write ]] && write=1
	names="$(neighbour_names | paste -sd, -)"
	subnets="$(neighbour_subnets | paste -sd, -)"
	ports="$(neighbour_ports | paste -sd, -)"
	routes="$(suggest_routes | paste -sd, -)"
	dns="$(suggest_dns | paste -sd, -)"
	color_init
	if [[ -n "$names" ]]; then
		printf '%sOpenVPN on this host:%s %s (subnet %s, port %s)\n' "$C_BOLD" "$C_RESET" "$names" "$subnets" "${ports:-none}"
	else
		printf '%sOpenVPN:%s no openvpn container on this host\n' "$C_BOLD" "$C_RESET"
	fi
	printf 'VPN_ENDPOINT=%s\n' "$(detect_public_ip || echo '<public-ip-or-dns>')"
	printf 'VPN_PORT=%s    %s# open it as UDP in the cloud firewall%s\n' "$(suggest_port)" "$C_DIM" "$C_RESET"
	printf 'VPN_SUBNET=%s\n' "$(suggest_subnet)"
	printf '%s# MODE=internal only:%s\n' "$C_DIM" "$C_RESET"
	printf 'VPN_ROUTES=%s\nVPN_DNS=%s\n' "$routes" "$dns"
	if ((write)); then
		[[ -f "$env" ]] || cp "$ROOT_DIR/vpn.env.example" "$env"
		load_env "$env"
		env_fill_empty "$env"
		printf 'Written to %s\n' "$env"
	fi
}
