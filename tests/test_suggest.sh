#!/usr/bin/env bash
# Tests for lib/suggest.sh. Run through tests/run.sh.
# shellcheck disable=SC2034,SC2016

detect_public_ip() { printf '198.51.100.7'; }

with_neighbour() {
	FAKE_PS_NAMES=$'web\nopenvpn-full'
	FAKE_OVPN_ENV=$'PATH=/usr/bin\nVPN_SUBNET=10.30.0.0/24\nVPN_PORT=1194'
	FAKE_OVPN_PORT=$'1194/udp -> 0.0.0.0:1194\n1194/udp -> [::]:1194'
	export FAKE_PS_NAMES FAKE_OVPN_ENV FAKE_OVPN_PORT
}

test_neighbour_absent() {
	ROOT_DIR="$T"
	assert_eq "$(neighbour_names)" ""
	assert_eq "$(suggest_subnet)" "10.30.0.0/24"
	cmd_suggest >"$T/out"
	assert_contains "$(<"$T/out")" "no openvpn container on this host"
}
test_neighbour_found_by_prefix() {
	with_neighbour
	assert_eq "$(neighbour_names)" "openvpn-full"
	assert_eq "$(neighbour_subnets)" "10.30.0.0/24"
	assert_eq "$(neighbour_ports)" "1194"
}
test_neighbour_subnet_default() {
	with_neighbour
	FAKE_OVPN_ENV="PATH=/usr/bin"
	assert_eq "$(neighbour_subnets)" "10.20.0.0/24"
}
test_subnet_skips_neighbour() {
	with_neighbour
	assert_eq "$(suggest_subnet)" "10.31.0.0/24"
}
test_subnet_skips_host_route() {
	FAKE_IP_ROUTE=$'default via 10.0.0.1 dev ens3\n10.30.0.0/15 dev ens3 proto kernel'
	export FAKE_IP_ROUTE
	assert_eq "$(suggest_subnet)" "10.250.1.0/24"
}
test_port_in_use() {
	FAKE_SS_OUT=$'UNCONN 0 0 0.0.0.0:41000 0.0.0.0:*\nUNCONN 0 0 [::]:41001 [::]:*'
	export FAKE_SS_OUT
	port_in_use 41000
	port_in_use 41001
	assert_fails port_in_use 410
}
test_port_avoids_neighbour_and_busy() {
	local i p
	with_neighbour
	for i in $(seq 1 20); do
		p="$(suggest_port)"
		((p >= 20000 && p <= 60000)) || fail "port out of range: $p"
		[[ "$p" != 1194 && "$p" != 51820 ]] || fail "bad port $p"
	done
}
test_port_skips_busy() {
	# shellcheck disable=SC2329  # called by suggest_port
	rand_between() {
		local n
		n=$(($(cat "$T/n" 2>/dev/null || echo 30000) + 1))
		printf '%s' "$n" >"$T/n"
		printf '%s' "$n"
	}
	FAKE_SS_OUT="UNCONN 0 0 0.0.0.0:30001 0.0.0.0:*"
	export FAKE_SS_OUT
	assert_eq "$(suggest_port)" "30002"
}
test_fill_keeps_set_values() {
	ROOT_DIR="$T"
	printf 'VPN_ENDPOINT=vpn.example.com\nVPN_PORT=40000\nVPN_SUBNET=10.99.0.0/24\n' >"$T/vpn.env"
	load_env "$T/vpn.env"
	env_fill_empty "$T/vpn.env"
	assert_eq "$(<"$T/vpn.env")" $'VPN_ENDPOINT=vpn.example.com\nVPN_PORT=40000\nVPN_SUBNET=10.99.0.0/24'
}
test_fill_fills_empty_port_and_subnet() {
	ROOT_DIR="$T"
	printf 'VPN_ENDPOINT=YOUR_SERVER_PUBLIC_IP_OR_DNS\nVPN_PORT=\nVPN_SUBNET=\n' >"$T/vpn.env"
	load_env "$T/vpn.env"
	env_fill_empty "$T/vpn.env" 2>/dev/null
	assert_contains "$(<"$T/vpn.env")" "VPN_ENDPOINT=198.51.100.7"
	assert_contains "$(<"$T/vpn.env")" "VPN_SUBNET=10.30.0.0/24"
	[[ "$(grep '^VPN_PORT=' "$T/vpn.env")" =~ ^VPN_PORT=[0-9]{5}$ ]] || fail "port not filled: $(<"$T/vpn.env")"
	assert_eq "$VPN_SUBNET" "10.30.0.0/24"
}
test_suggest_write_only_with_flag() {
	ROOT_DIR="$T"
	printf 'MODE=full\nVPN_ENDPOINT=\nVPN_PORT=\nVPN_SUBNET=\n' >"$T/vpn.env"
	cmd_suggest >/dev/null
	assert_eq "$(grep -c '=$' "$T/vpn.env")" "3"
	cmd_suggest --write >/dev/null
	assert_contains "$(<"$T/vpn.env")" "VPN_ENDPOINT=198.51.100.7"
	assert_contains "$(<"$T/vpn.env")" "VPN_SUBNET=10.30.0.0/24"
}
test_fill_rejects_non_ip_endpoint() {
	ROOT_DIR="$T"
	printf 'VPN_ENDPOINT=\nVPN_PORT=40000\nVPN_SUBNET=10.99.0.0/24\n' >"$T/vpn.env"
	load_env "$T/vpn.env"
	# shellcheck disable=SC2329 # called by env_fill_empty
	detect_public_ip() { printf '<html>\nportal</html>'; }
	assert_fails_with "Cannot detect the public IP" env_fill_empty "$T/vpn.env"
	assert_contains "$(<"$T/vpn.env")" "VPN_ENDPOINT="
	assert_not_contains "$(<"$T/vpn.env")" "html"
}
