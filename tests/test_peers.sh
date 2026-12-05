#!/usr/bin/env bash
# Tests for lib/peers.sh. Run through tests/run.sh.
# shellcheck disable=SC2034,SC2016

setup_env() {
	ROOT_DIR="$T"
	MODE=full VPN_ENDPOINT=203.0.113.5 VPN_PORT=40123 VPN_SUBNET=10.30.0.0/24
	AMNEZIAWG_GO_VERSION=v3.1.20261116 AMNEZIAWG_TOOLS_VERSION=v3.1.20260812
}

test_server_keys_once() {
	setup_env
	server_keys_ensure
	assert_eq "$(<"$T/awg-data/server.key")" "fk1="
	assert_eq "$(<"$T/awg-data/server.pub")" "pub-fk1="
	: >"$FAKE_DOCKER_LOG"
	server_keys_ensure
	[[ ! -s "$FAKE_DOCKER_LOG" ]] || fail "second call ran docker: $(<"$FAKE_DOCKER_LOG")"
}
test_genkey_without_stdin() {
	setup_env
	server_keys_ensure
	assert_contains "$(head -1 "$FAKE_DOCKER_LOG")" "run --rm local/amneziawg"
	assert_not_contains "$(head -1 "$FAKE_DOCKER_LOG")" " -i "
}
test_server_ip() {
	setup_env
	assert_eq "$(server_ip)" "10.30.0.1"
}
test_next_ip_starts_at_2() {
	setup_env
	assert_eq "$(peer_next_ip u/phone)" "10.30.0.2"
}
test_next_ip_skips_used() {
	setup_env
	peer_create u/a
	peer_create u/b
	assert_eq "$(peer_ip u/a)" "10.30.0.2"
	assert_eq "$(peer_ip u/b)" "10.30.0.3"
	assert_eq "$(peer_next_ip c)" "10.30.0.4"
}
test_next_ip_reuses_freed() {
	setup_env
	peer_create u/a
	peer_create u/b
	peer_create u/c
	peer_delete u/b
	assert_eq "$(peer_next_ip d)" "10.30.0.3"
}
test_next_ip_static() {
	setup_env
	STATIC_CLIENTS="u/phone=10.30.0.50"
	assert_eq "$(peer_next_ip u/phone)" "10.30.0.50"
}
test_next_ip_skips_static_of_others() {
	setup_env
	STATIC_CLIENTS="u/phone=10.30.0.2"
	assert_eq "$(peer_next_ip other)" "10.30.0.3"
}
test_next_ip_exhausted() {
	setup_env
	VPN_SUBNET=10.30.0.0/30
	peer_create u/a
	assert_eq "$(peer_ip u/a)" "10.30.0.2"
	assert_fails_with "no free IP in VPN_SUBNET" peer_create u/b
	[[ ! -e "$T/awg-data/peers/u/b.key" ]] || fail "files left for b"
}
test_create_perms() {
	setup_env
	peer_create u/phone
	assert_eq "$(stat -c %a "$T/awg-data")" "700"
	assert_eq "$(stat -c %a "$T/awg-data/peers")" "700"
	for f in key pub psk ip; do
		assert_eq "$(stat -c %a "$T/awg-data/peers/u/phone.$f")" "600"
	done
	assert_eq "$(peer_pub u/phone)" "pub-$(<"$T/awg-data/peers/u/phone.key")"
}
test_create_existing_fails() {
	setup_env
	peer_create u/phone
	assert_fails_with "exists" peer_create u/phone
}
test_rekey_keeps_ip() {
	setup_env
	peer_create u/phone
	local old
	old="$(<"$T/awg-data/peers/u/phone.key")"
	peer_rekey u/phone
	assert_eq "$(peer_ip u/phone)" "10.30.0.2"
	[[ "$(<"$T/awg-data/peers/u/phone.key")" != "$old" ]] || fail "key unchanged"
}
test_delete_removes_files() {
	setup_env
	peer_create u/phone
	peer_delete u/phone
	assert_fails peer_exists u/phone
	[[ -z "$(ls -A "$T/awg-data/peers")" ]] || fail "files left: $(ls "$T/awg-data/peers")"
}
test_peer_names_sorted() {
	setup_env
	peer_create u/zed
	peer_create u/amy
	assert_eq "$(peer_names | tr '\n' ' ')" "u/amy u/zed "
}
test_next_ip_static_held_by_other() {
	setup_env
	peer_create u/a
	STATIC_CLIENTS="u/b=10.30.0.2"
	assert_fails_with "'u/a' has it" peer_next_ip u/b
}
test_next_ip_ignores_missing_ip_file() {
	setup_env
	peer_create u/a
	rm "$T/awg-data/peers/u/a.ip"
	set -o pipefail
	assert_eq "$(peer_next_ip u/b)" "10.30.0.2"
}
