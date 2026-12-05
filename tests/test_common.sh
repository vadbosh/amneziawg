#!/usr/bin/env bash
# Tests for lib/common.sh. Run through tests/run.sh.
# Tests set the variables validate_env reads, so shellcheck sees them as unused.
# shellcheck disable=SC2034,SC2016

# base_env — a valid full-mode configuration; tests override one key.
base_env() {
	MODE=full VPN_ENDPOINT=203.0.113.5 VPN_PORT=40123 VPN_SUBNET=10.30.0.0/24
	AMNEZIAWG_GO_VERSION=v3.1.20261116 AMNEZIAWG_TOOLS_VERSION=v3.1.20260812
}

test_base_env_valid() {
	base_env
	validate_env
}
test_mode_required() {
	base_env
	MODE=bogus
	assert_fails_with "MODE" validate_env
}
test_internal_needs_routes() {
	base_env
	MODE=internal VPN_DNS=10.0.0.2 VPN_ROUTES=
	assert_fails_with "VPN_ROUTES" validate_env
}
test_internal_needs_dns() {
	base_env
	MODE=internal VPN_ROUTES=10.0.0.0/16 VPN_DNS=
	assert_fails_with "VPN_DNS" validate_env
}
test_internal_rejects_default_route() {
	base_env
	MODE=internal VPN_DNS=10.0.0.2 VPN_ROUTES=0.0.0.0/0
	assert_fails_with "0.0.0.0/0" validate_env
}
test_full_dns_default() {
	base_env
	validate_env
	assert_eq "$VPN_DNS" "1.1.1.1,8.8.8.8"
}
test_port_range() {
	base_env
	VPN_PORT=0
	assert_fails_with "VPN_PORT" validate_env
	VPN_PORT=65536
	assert_fails_with "VPN_PORT" validate_env
	VPN_PORT=abc
	assert_fails_with "VPN_PORT" validate_env
	VPN_PORT=
	assert_fails_with "VPN_PORT" validate_env
}
test_subnet_prefix() {
	base_env
	VPN_SUBNET=10.30.0.0/15
	assert_fails_with "VPN_SUBNET" validate_env
	VPN_SUBNET=10.30.0.0/31
	assert_fails_with "VPN_SUBNET" validate_env
	VPN_SUBNET=10.30.0.0/16
	validate_env
	VPN_SUBNET=10.30.0.0/30
	validate_env
}
test_subnet_host_bits() {
	base_env
	VPN_SUBNET=10.30.0.5/24
	assert_fails_with "10.30.0.0/24" validate_env
}
test_mtu_default_1280() {
	base_env
	VPN_MTU=
	validate_env
	assert_eq "$VPN_MTU" "1280"
}
test_mtu_range() {
	base_env
	VPN_MTU=1279
	assert_fails_with "VPN_MTU" validate_env
	VPN_MTU=1389
	assert_fails_with "VPN_MTU" validate_env
	VPN_MTU=1388
	validate_env
}
test_versions_required() {
	base_env
	AMNEZIAWG_GO_VERSION=
	assert_fails_with "AMNEZIAWG_GO_VERSION" validate_env
	base_env
	AMNEZIAWG_TOOLS_VERSION=3.1.20260812
	assert_fails_with "AMNEZIAWG_TOOLS_VERSION" validate_env
}
test_endpoint_required() {
	base_env
	VPN_ENDPOINT=
	assert_fails_with "VPN_ENDPOINT" validate_env
	VPN_ENDPOINT='a;id'
	assert_fails_with "VPN_ENDPOINT" validate_env
}
test_static_clients_valid() {
	base_env
	STATIC_CLIENTS="u/phone=10.30.0.10, u/win=10.30.0.11"
	validate_env
}
test_static_clients_outside_subnet() {
	base_env
	STATIC_CLIENTS="u/phone=10.31.0.10"
	assert_fails_with "u/phone=10.31.0.10" validate_env
}
test_static_clients_server_ip() {
	base_env
	STATIC_CLIENTS="u/phone=10.30.0.1"
	assert_fails_with "u/phone=10.30.0.1" validate_env
}
test_static_clients_network_broadcast() {
	base_env
	STATIC_CLIENTS="u/phone=10.30.0.0"
	assert_fails_with "u/phone=10.30.0.0" validate_env
	STATIC_CLIENTS="u/phone=10.30.0.255"
	assert_fails_with "u/phone=10.30.0.255" validate_env
}
test_static_clients_duplicate_ip() {
	base_env
	STATIC_CLIENTS="u/phone=10.30.0.10,u/win=10.30.0.10"
	assert_fails_with "10.30.0.10" validate_env
}
test_static_clients_bad_name() {
	base_env
	STATIC_CLIENTS='a;id=10.30.0.10'
	assert_fails_with "a;id" validate_env
}
test_awg_i_no_newline() {
	base_env
	AWG_I1=$'<b 0x01>\n[Peer]'
	assert_fails_with "AWG_I1" validate_env
	AWG_I1='<b 0xc000><r 16>'
	validate_env
}
test_int_ip_roundtrip() {
	assert_eq "$(ip_to_int 10.30.0.1)" "169738241"
	assert_eq "$(int_to_ip 169738241)" "10.30.0.1"
	assert_eq "$(int_to_ip "$(ip_to_int 255.255.255.255)")" "255.255.255.255"
}
test_first_last_host() {
	assert_eq "$(cidr_first_host 10.30.0.0/24)" "10.30.0.1"
	assert_eq "$(cidr_last_host 10.30.0.0/24)" "10.30.0.254"
	assert_eq "$(cidr_last_host 10.30.0.0/30)" "10.30.0.2"
}
test_ip_in_cidr() {
	ip_in_cidr 10.30.0.7 10.30.0.0/24
	assert_fails ip_in_cidr 10.31.0.7 10.30.0.0/24
}
test_valid_name() {
	valid_name phone
	valid_name win-10.a_b
	assert_fails valid_name 'a;id'
	assert_fails valid_name '-x'
	assert_fails valid_name '..'
	assert_fails valid_name ''
}
test_set_env_key_replaces_and_appends() {
	printf '# c\nVPN_PORT=\nMODE=full\n' >"$T/vpn.env"
	set_env_key VPN_PORT 40123 "$T/vpn.env"
	set_env_key VPN_MTU 1280 "$T/vpn.env"
	assert_eq "$(cat "$T/vpn.env")" $'# c\nVPN_PORT=40123\nMODE=full\nVPN_MTU=1280'
}
test_load_env_does_not_eval() {
	printf 'MODE=$(touch %s/x)\n' "$T" >"$T/vpn.env"
	load_env "$T/vpn.env"
	[[ ! -e "$T/x" ]] || fail "load_env ran a command"
	assert_eq "$MODE" "\$(touch $T/x)"
}
test_image_tag() {
	base_env
	assert_eq "$(image_tag)" "local/amneziawg:v3.1.20261116-v3.1.20260812"
}
test_load_env_ignores_unknown_keys() {
	CONTAINER=amneziawg
	printf 'CONTAINER=openvpn\nPATH=/nowhere\nMODE=full\n' >"$T/vpn.env"
	load_env "$T/vpn.env" 2>"$T/err"
	assert_eq "$CONTAINER" "amneziawg"
	assert_eq "$MODE" "full"
	[[ "$PATH" != /nowhere ]] || fail "PATH overwritten"
	assert_contains "$(<"$T/err")" "CONTAINER"
}
test_internal_rejects_subnet_inside_routes() {
	base_env
	MODE=internal VPN_DNS=10.0.0.2 VPN_ROUTES=10.0.0.0/8
	assert_fails_with "VPN_SUBNET 10.30.0.0/24 overlaps VPN_ROUTES 10.0.0.0/8" validate_env
	VPN_ROUTES=10.0.0.0/16
	validate_env
}
