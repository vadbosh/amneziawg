#!/usr/bin/env bash
# Tests for users and their devices: clients/<user>/<device>.conf. Run through
# tests/run.sh.
# shellcheck disable=SC2034,SC2016

detect_public_ip() { printf '198.51.100.7'; }

# dev_installed <users> [devices] — a finished install; docker log cleared.
dev_installed() {
	ROOT_DIR="$T"
	cp "$TESTS_DIR/../vpn.env.example" "$T/vpn.env.example"
	cp "$T/vpn.env.example" "$T/vpn.env"
	set_env_key USERS "$1" "$T/vpn.env"
	set_env_key DEVICES "${2:-android,windows}" "$T/vpn.env"
	FAKE_CONTAINER_STATE=exited cmd_install >"$T/install.out" 2>&1
	: >"$FAKE_DOCKER_LOG"
}
# legacy <name> <from> — turn the client <from> into a pre-devices client
# <name>: peers/<name>.* and clients/<name>.conf, as an older awgvpn left them.
legacy() {
	local f
	for f in key pub psk ip; do mv "$T/awg-data/peers/$2.$f" "$T/awg-data/peers/$1.$f"; done
	mv "$T/clients/$2.conf" "$T/clients/$1.conf"
	mv "$T/clients/$2.png" "$T/clients/$1.png"
	rmdir "$T/awg-data/peers/${2%/*}" "$T/clients/${2%/*}" 2>/dev/null || true
}

# --- names ---

test_valid_peer() {
	valid_peer alice/android
	valid_peer bob/my-pc.2
	assert_fails valid_peer alice
	assert_fails valid_peer alice/android/x
	assert_fails valid_peer /android
	assert_fails valid_peer alice/
	assert_fails valid_peer 'alice/..'
	assert_fails valid_peer 'a;id/android'
}
test_devices_default() {
	ROOT_DIR="$T"
	MODE=full VPN_ENDPOINT=203.0.113.5 VPN_PORT=40123 VPN_SUBNET=10.30.0.0/24
	AMNEZIAWG_GO_VERSION=v3.1.20261116 AMNEZIAWG_TOOLS_VERSION=v3.1.20260812
	DEVICES=
	validate_env
	assert_eq "$DEVICES" "android,windows,linux"
}
test_devices_invalid() {
	ROOT_DIR="$T"
	MODE=full VPN_ENDPOINT=203.0.113.5 VPN_PORT=40123 VPN_SUBNET=10.30.0.0/24
	AMNEZIAWG_GO_VERSION=v3.1.20261116 AMNEZIAWG_TOOLS_VERSION=v3.1.20260812
	DEVICES='android,a;b'
	assert_fails_with "DEVICES" validate_env
}
test_config_peers() {
	ROOT_DIR="$T"
	USERS="alice bob" DEVICES="android,windows"
	assert_eq "$(config_peers | paste -sd' ' -)" "alice/android alice/windows bob/android bob/windows"
}
test_static_clients_need_a_device() {
	ROOT_DIR="$T"
	MODE=full VPN_ENDPOINT=203.0.113.5 VPN_PORT=40123 VPN_SUBNET=10.30.0.0/24
	AMNEZIAWG_GO_VERSION=v3.1.20261116 AMNEZIAWG_TOOLS_VERSION=v3.1.20260812
	STATIC_CLIENTS="phone=10.30.0.5"
	assert_fails_with "user/device" validate_env
	STATIC_CLIENTS="alice/android=10.30.0.5"
	validate_env
}

# --- layout ---

test_install_user_devices() {
	dev_installed "alice bob"
	assert_file "$T/clients/alice/android.conf"
	assert_file "$T/clients/alice/android.png"
	assert_file "$T/clients/alice/windows.conf"
	assert_file "$T/clients/bob/android.conf"
	assert_eq "$(stat -c %a "$T/clients/alice")" "700"
	assert_eq "$(stat -c %a "$T/awg-data/peers/alice")" "700"
	assert_eq "$(stat -c %a "$T/clients/alice/android.conf")" "600"
	assert_eq "$(peer_names | paste -sd' ' -)" "alice/android alice/windows bob/android bob/windows"
	assert_contains "$(<"$T/awg-data/awg0.conf")" "# alice/android"
	[[ "$(peer_ip alice/android)" != "$(peer_ip alice/windows)" ]] || fail "two devices share an IP"
	[[ "$(peer_key alice/android)" != "$(peer_key alice/windows)" ]] || fail "two devices share a key"
}
test_peer_names_lists_legacy_too() {
	dev_installed "alice"
	legacy phone alice/android
	assert_eq "$(peer_names | paste -sd' ' -)" "alice/windows phone"
}

# --- add, qr, revoke ---

test_add_user_gets_every_device() {
	dev_installed "alice"
	cmd_add bob carol >/dev/null 2>&1
	assert_file "$T/clients/bob/android.conf"
	assert_file "$T/clients/bob/windows.conf"
	assert_file "$T/clients/carol/windows.conf"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "syncconf"
}
test_add_one_device() {
	dev_installed "alice"
	cmd_add bob/ipad >/dev/null 2>&1
	assert_file "$T/clients/bob/ipad.conf"
	[[ ! -e "$T/clients/bob/android.conf" ]] || fail "add bob/ipad issued other devices"
}
test_add_rejects_bad_device_before_docker() {
	dev_installed "alice"
	assert_fails_with "'alice/a;id'" cmd_add 'alice/a;id' 'x/y/z'
	assert_fails_with "'x/y/z'" cmd_add 'alice/a;id' 'x/y/z'
	[[ ! -s "$FAKE_DOCKER_LOG" ]] || fail "docker ran: $(<"$FAKE_DOCKER_LOG")"
}
test_qr_device() {
	dev_installed "alice"
	assert_contains "$(cmd_qr alice/android)" "QR:"
	assert_fails_with "user/device" cmd_qr alice
}
test_revoke_device() {
	dev_installed "alice"
	cmd_revoke alice/android >/dev/null 2>&1
	assert_fails peer_exists alice/android
	[[ ! -e "$T/clients/alice/android.conf" && ! -e "$T/clients/alice/android.png" ]] || fail "profile left"
	assert_file "$T/clients/alice/windows.conf"
}
test_revoke_user_removes_every_device() {
	dev_installed "alice bob"
	cmd_revoke alice >/dev/null 2>&1
	assert_eq "$(peer_names | paste -sd' ' -)" "bob/android bob/windows"
	[[ ! -e "$T/clients/alice" && ! -e "$T/awg-data/peers/alice" ]] || fail "alice dirs left"
	assert_not_contains "$(<"$T/awg-data/awg0.conf")" "# alice/"
}
test_revoke_unknown_user() {
	dev_installed "alice"
	assert_fails_with "unknown client: ghost" cmd_revoke ghost
}
test_revoke_legacy_name() {
	dev_installed "alice"
	legacy phone alice/android
	cmd_revoke phone >/dev/null 2>&1
	assert_fails peer_exists phone
	[[ ! -e "$T/clients/phone.conf" ]] || fail "legacy profile left"
}

# --- mv ---

test_mv_keeps_key_and_address() {
	local key ip
	dev_installed "alice"
	legacy phone alice/android
	key="$(peer_key phone)" ip="$(peer_ip phone)"
	cmd_mv phone alice/android >"$T/out" 2>&1
	assert_eq "$(peer_key alice/android)" "$key"
	assert_eq "$(peer_ip alice/android)" "$ip"
	assert_fails peer_exists phone
	assert_file "$T/clients/alice/android.conf"
	assert_file "$T/clients/alice/android.png"
	[[ ! -e "$T/clients/phone.conf" && ! -e "$T/clients/phone.png" ]] || fail "old profile left"
	assert_contains "$(<"$T/clients/alice/android.conf")" "Address = $ip/32"
	assert_contains "$(<"$T/awg-data/awg0.conf")" "# alice/android"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "syncconf"
}
test_mv_refuses_existing_target() {
	dev_installed "alice"
	legacy phone alice/android
	assert_fails_with "exists" cmd_mv phone alice/windows
	assert_file "$T/awg-data/peers/phone.key"
}
test_mv_needs_user_device_target() {
	dev_installed "alice"
	legacy phone alice/android
	assert_fails_with "user/device" cmd_mv phone android
}

# --- list, doctor ---

test_list_shows_user_device() {
	dev_installed "alice"
	FAKE_CONTAINER_STATE=running cmd_list >"$T/out" 2>&1
	assert_contains "$(<"$T/out")" "alice/android"
}
test_doctor_warns_legacy_names() {
	dev_installed "alice"
	legacy phone alice/android
	cmd_doctor >"$T/out" 2>&1 || true
	assert_contains "$(grep -E '^(ok|warn|fail) names:' "$T/out")" "warn names"
	assert_contains "$(<"$T/out")" "./awgvpn mv phone <user>/<device>"
}

# --- a bare name that is both an 0.1.0 client and a user ---

test_revoke_refuses_name_that_is_client_and_user() {
	dev_installed "alice phone"
	legacy alice phone/android
	cmd_add alice/android >/dev/null 2>&1
	assert_fails_with "both" cmd_revoke alice
	assert_file "$T/awg-data/peers/alice.key"
	assert_file "$T/awg-data/peers/alice/android.key"
}
test_add_bare_legacy_name_rewrites_it() {
	dev_installed "alice"
	legacy phone alice/android
	cmd_add phone >/dev/null 2>&1
	assert_fails peer_exists phone/android
	assert_file "$T/clients/phone.conf"
}
test_rewrite_hint_names_legacy_client_as_is() {
	dev_installed "alice"
	legacy phone alice/android
	FAKE_CONTAINER_STATE=running
	set_env_key VPN_DNS 9.9.9.9 "$T/vpn.env"
	cmd_up >"$T/out" 2>&1
	assert_contains "$(<"$T/out")" "./awgvpn add alice/android alice/windows phone"
}
test_peer_names_ignores_dir_named_like_a_key() {
	dev_installed "x.key"
	assert_eq "$(peer_names | paste -sd' ' -)" "x.key/android x.key/windows"
}
test_mv_checks_every_file_first() {
	dev_installed "alice"
	legacy phone alice/android
	rm "$T/awg-data/peers/phone.psk"
	assert_fails_with "phone.psk" cmd_mv phone alice/android
	assert_file "$T/awg-data/peers/phone.key"
	[[ ! -e "$T/awg-data/peers/alice/android.key" ]] || fail "key moved before the check"
}
test_mv_warns_about_static_address() {
	dev_installed "alice"
	legacy phone alice/android
	set_env_key STATIC_CLIENTS "alice/android=10.30.0.50" "$T/vpn.env"
	FAKE_CONTAINER_STATE=running cmd_mv phone alice/android >"$T/out" 2>&1
	assert_contains "$(<"$T/out")" "10.30.0.50"
}
