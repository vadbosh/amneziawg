#!/usr/bin/env bash
# Tests for lib/render.sh. Run through tests/run.sh.
# shellcheck disable=SC2034,SC2016

setup_env() {
	ROOT_DIR="$T"
	MODE=full VPN_ENDPOINT=203.0.113.5 VPN_PORT=40123 VPN_SUBNET=10.30.0.0/24
	AMNEZIAWG_GO_VERSION=v3.1.20261116 AMNEZIAWG_TOOLS_VERSION=v3.1.20260812
	validate_env
	server_keys_ensure
	obfs_generate "$VPN_MTU" HPK= >"$T/awg-data/obfs.env"
	peer_create u/phone
}

test_server_interface() {
	local out
	setup_env
	out="$(render_server_conf)"
	assert_contains "$out" $'[Interface]\nAddress = 10.30.0.1/24\nListenPort = 51820\nPrivateKey = fk1=\nMTU = 1280\n'
	assert_contains "$out" "S1 = $(obfs_get "$T/awg-data/obfs.env" S1)"
	assert_contains "$out" "S4 = "
	assert_contains "$out" "H1 = $(obfs_get "$T/awg-data/obfs.env" H1)"
	assert_contains "$out" "H4 = "
	assert_contains "$out" "HeaderProtectionKey = HPK="
	assert_contains "$out" "RandomTrailers = 1"
	assert_not_contains "$out" "Jc"
	assert_not_contains "$out" "Jmin"
	assert_not_contains "$out" "DNS"
}
test_server_peer() {
	local out
	setup_env
	out="$(render_server_conf)"
	assert_contains "$out" $'[Peer]\n# u/phone\nPublicKey = pub-fk2=\nPresharedKey = fk3=\nAllowedIPs = 10.30.0.2/32'
}
test_server_no_peers() {
	setup_env
	peer_delete u/phone
	assert_not_contains "$(render_server_conf)" "[Peer]"
}
test_client_full() {
	local out
	setup_env
	out="$(render_client_conf u/phone)"
	assert_contains "$out" $'[Interface]\nPrivateKey = fk2=\nAddress = 10.30.0.2/32\nDNS = 1.1.1.1, 8.8.8.8\nMTU = 1280\n'
	assert_contains "$out" "Jc = $(obfs_get "$T/awg-data/obfs.env" Jc)"
	assert_contains "$out" "Jmax = "
	assert_contains "$out" "HeaderProtectionKey = HPK="
	assert_contains "$out" "RandomTrailers = 1"
	assert_contains "$out" $'[Peer]\nPublicKey = pub-fk1=\nPresharedKey = fk3=\nEndpoint = 203.0.113.5:40123\nAllowedIPs = 0.0.0.0/0, ::/0\nPersistentKeepalive = 25'
}
test_client_internal() {
	local out
	setup_env
	MODE=internal VPN_ROUTES="10.0.0.0/16" VPN_DNS=10.0.0.2
	out="$(render_client_conf u/phone)"
	assert_contains "$out" "AllowedIPs = 10.0.0.0/16, 10.30.0.0/24"
	assert_contains "$out" "DNS = 10.0.0.2"
	assert_not_contains "$out" "::/0"
}
test_client_i1_only_when_set() {
	setup_env
	assert_not_contains "$(render_client_conf u/phone)" "I1"
	AWG_I1='<b 0xc000><r 16>'
	assert_contains "$(render_client_conf u/phone)" "I1 = <b 0xc000><r 16>"
	assert_not_contains "$(render_client_conf u/phone)" "I2"
}
test_client_never_disablecookies_or_padding() {
	setup_env
	assert_not_contains "$(render_client_conf u/phone)" "DisableCookies"
	assert_not_contains "$(render_client_conf u/phone)" "ContentPadding"
	assert_not_contains "$(render_server_conf)" "DisableCookies"
}
test_conf_interface() {
	setup_env
	render_server_conf >"$T/a.conf"
	assert_contains "$(conf_interface "$T/a.conf")" "ListenPort = 51820"
	assert_not_contains "$(conf_interface "$T/a.conf")" "[Peer]"
}
test_changes_none() {
	setup_env
	profile_state >"$T/state"
	assert_eq "$(profile_changes "$T/state")" ""
}
test_changes_all_on_dns() {
	setup_env
	profile_state >"$T/state"
	VPN_DNS=9.9.9.9
	assert_eq "$(profile_changes "$T/state")" "all"
}
test_changes_all_on_obfs() {
	setup_env
	profile_state >"$T/state"
	obfs_regen_junk "$T/awg-data/obfs.env" 1280
	assert_eq "$(profile_changes "$T/state")" "all"
}
test_changes_name_on_static_ip() {
	setup_env
	peer_create u/win
	profile_state >"$T/state"
	printf '10.30.0.77\n' >"$T/awg-data/peers/u/win.ip"
	assert_eq "$(profile_changes "$T/state")" "u/win"
}
test_changes_new_peer_not_reported() {
	setup_env
	profile_state >"$T/state"
	peer_create u/win
	assert_eq "$(profile_changes "$T/state")" ""
}
test_changes_all_when_no_old_state() {
	setup_env
	assert_eq "$(profile_changes "$T/none")" "all"
}
