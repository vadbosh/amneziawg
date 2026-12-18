#!/usr/bin/env bash
# Tests for lib/cmd.sh. Run through tests/run.sh.
# shellcheck disable=SC2034,SC2016,SC2089,SC2090  # JSON fixtures hold literal quotes

test_dispatch_unknown_exits_2() {
	local rc=0
	awgvpn_dispatch bogus 2>"$T/err" || rc=$?
	assert_eq "$rc" "2"
	assert_contains "$(<"$T/err")" "Unknown command: bogus"
}
test_dispatch_no_args_exits_2() {
	local rc=0
	awgvpn_dispatch 2>/dev/null || rc=$?
	assert_eq "$rc" "2"
}
test_help_lists_every_command() {
	local out c
	out="$(awgvpn_dispatch help)"
	for c in install up add qr revoke list status doctor suggest rotate upgrade down uninstall; do
		assert_contains "$out" "  $c"
	done
}

# --- install, up, add, qr, revoke ---

detect_public_ip() { printf '198.51.100.7'; }

# fresh — an empty install directory with the example vpn.env.
fresh() {
	ROOT_DIR="$T"
	cp "$TESTS_DIR/../vpn.env.example" "$T/vpn.env.example"
	FAKE_CONTAINER_STATE=exited
	export FAKE_CONTAINER_STATE
}
# installed <users> — a finished install with those clients; docker log cleared.
installed() {
	fresh
	cp "$T/vpn.env.example" "$T/vpn.env"
	set_env_key USERS "$1" "$T/vpn.env"
	set_env_key DEVICES android "$T/vpn.env"
	cmd_install >"$T/install.out" 2>&1
	FAKE_CONTAINER_STATE=running
	: >"$FAKE_DOCKER_LOG"
}
data_snapshot() { (cd "$T" && find awg-data clients vpn.env -type f ! -name '*.prev' -print0 | sort -z | xargs -0 sha256sum); }

test_install_idempotent() {
	local before
	installed "phone win"
	before="$(data_snapshot)"
	cmd_install >/dev/null 2>&1
	assert_eq "$(data_snapshot)" "$before"
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "genkey"
}
test_install_fills_env_and_issues_users() {
	installed "phone win"
	assert_contains "$(<"$T/vpn.env")" "VPN_ENDPOINT=198.51.100.7"
	assert_contains "$(<"$T/vpn.env")" "VPN_SUBNET=10.30.0.0/24"
	assert_file "$T/clients/phone/android.conf"
	assert_file "$T/clients/win/android.png"
	assert_eq "$(stat -c %a "$T/clients")" "700"
	assert_eq "$(stat -c %a "$T/clients/phone/android.conf")" "600"
	assert_file "$T/awg-data/obfs.env"
	assert_file "$T/awg-data/profile.state"
	obfs_check "$T/awg-data/obfs.env" 1280
}
test_add_rejects_bad_name_before_docker() {
	installed ""
	assert_fails_with "a;id" cmd_add good 'a;id' '$(id)'
	assert_fails_with '$(id)' cmd_add good 'a;id' '$(id)'
	[[ ! -s "$FAKE_DOCKER_LOG" ]] || fail "docker called: $(<"$FAKE_DOCKER_LOG")"
	[[ ! -e "$T/clients/good/android.conf" ]] || fail "good.conf written"
}
test_add_file_bad_line() {
	installed ""
	printf 'ok1\nbad name\n' >"$T/names"
	assert_fails_with "bad name" cmd_add --file "$T/names"
	[[ ! -e "$T/clients/ok1/android.conf" ]] || fail "ok1.conf written"
}
test_add_before_install() {
	fresh
	cp "$T/vpn.env.example" "$T/vpn.env"
	assert_fails_with "install" cmd_add phone
}
test_add_new_syncs() {
	installed "phone"
	cmd_add win >/dev/null 2>&1
	assert_file "$T/clients/win/android.conf"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "syncconf"
}
test_add_existing_keeps_keys() {
	local key
	installed "phone"
	key="$(<"$T/awg-data/peers/phone/android.key")"
	rm "$T/clients/phone/android.conf"
	cmd_add phone >/dev/null 2>&1
	assert_eq "$(<"$T/awg-data/peers/phone/android.key")" "$key"
	assert_file "$T/clients/phone/android.conf"
}
test_add_reissue_changes_key() {
	local key
	installed "phone"
	key="$(<"$T/awg-data/peers/phone/android.key")"
	cmd_add --reissue phone >/dev/null 2>&1
	[[ "$(<"$T/awg-data/peers/phone/android.key")" != "$key" ]] || fail "key unchanged"
	assert_contains "$(<"$T/clients/phone/android.conf")" "PrivateKey = $(<"$T/awg-data/peers/phone/android.key")"
}
test_add_qr_failure_keeps_conf() {
	installed ""
	FAKE_QR_RC=1 cmd_add big >"$T/out" 2>&1
	assert_file "$T/clients/big/android.conf"
	[[ ! -e "$T/clients/big/android.png" ]] || fail "empty png left"
	assert_contains "$(<"$T/out")" "too large for a QR code"
}
test_qr_prints() {
	installed "phone"
	assert_contains "$(cmd_qr phone/android)" "QR:[Interface]"
	assert_fails_with "unknown client" cmd_qr nobody/android
}
test_revoke_unknown() {
	installed "phone"
	assert_fails_with "unknown client: ghost" cmd_revoke phone ghost
	assert_file "$T/clients/phone/android.conf"
}
test_revoke_removes_and_syncs() {
	installed "phone win"
	cmd_revoke phone >/dev/null 2>&1
	[[ ! -e "$T/clients/phone/android.conf" && ! -e "$T/clients/phone/android.png" ]] || fail "profile left"
	assert_fails peer_exists phone/android
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "syncconf"
	assert_not_contains "$(<"$T/awg-data/awg0.conf")" "# phone"
}
test_up_before_install() {
	fresh
	cp "$T/vpn.env.example" "$T/vpn.env"
	assert_fails_with "install" cmd_up
}
test_up_issues_new_users() {
	installed "phone"
	set_env_key USERS "phone win" "$T/vpn.env"
	cmd_up >/dev/null 2>&1
	assert_file "$T/clients/win/android.conf"
}
test_up_prints_add_all_on_dns_change() {
	installed "phone win"
	set_env_key VPN_DNS "9.9.9.9" "$T/vpn.env"
	cmd_up >"$T/out" 2>&1
	assert_contains "$(<"$T/out")" "./awgvpn add phone/android win/android"
}
test_up_prints_one_name_on_static_change() {
	installed "phone win"
	set_env_key STATIC_CLIENTS "win/android=10.30.0.50" "$T/vpn.env"
	cmd_up >"$T/out" 2>&1
	assert_eq "$(peer_ip win/android)" "10.30.0.50"
	assert_contains "$(<"$T/out")" "./awgvpn add win/android"
	assert_not_contains "$(<"$T/out")" "add phone/"
}
test_up_applies_port_change() {
	installed "phone"
	set_env_key VPN_PORT 40999 "$T/vpn.env"
	FAKE_COMPOSE_HASH=h2 cmd_up >/dev/null 2>&1
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "up -d --force-recreate"
	assert_contains "$(grep '^env:' "$FAKE_DOCKER_LOG" | tail -n1)" "VPN_PORT=40999"
}
test_up_port_failure_runs_previous_port() {
	local old rc=0
	installed "phone"
	old="$(sed -n 's/^VPN_PORT=//p' "$T/vpn.env")"
	set_env_key VPN_PORT 40999 "$T/vpn.env"
	(FAKE_COMPOSE_HASH=h2 FAKE_HEALTH=unhealthy cmd_up) >"$T/out" 2>&1 || rc=$?
	assert_eq "$rc" "1"
	assert_eq "$(grep -c -- '--force-recreate' "$FAKE_DOCKER_LOG")" "2"
	assert_contains "$(grep '^env:' "$FAKE_DOCKER_LOG" | tail -n1)" "VPN_PORT=$old"
	assert_contains "$(<"$T/out")" "previous"
}
test_up_unchanged_compose_does_not_recreate() {
	installed "phone"
	cmd_up >/dev/null 2>&1
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "up -d"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "syncconf"
}
test_up_builds_image_for_new_versions() {
	installed "phone"
	set_env_key AMNEZIAWG_GO_VERSION v3.2.0 "$T/vpn.env"
	FAKE_IMAGE_RC=1 FAKE_COMPOSE_HASH=h2 cmd_up >/dev/null 2>&1
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "docker-compose.yml build"
	assert_contains "$(grep '^env:' "$FAKE_DOCKER_LOG" | tail -n1)" "GO=v3.2.0"
}
test_up_readdresses_on_subnet_change() {
	installed "phone win"
	set_env_key VPN_SUBNET 10.31.0.0/24 "$T/vpn.env"
	set_env_key STATIC_CLIENTS "win/android=10.31.0.2" "$T/vpn.env"
	cmd_up >"$T/out" 2>&1
	assert_eq "$(peer_ip win/android)" "10.31.0.2"
	assert_eq "$(peer_ip phone/android)" "10.31.0.3"
	assert_contains "$(<"$T/out")" "./awgvpn add phone/android win/android"
	assert_contains "$(<"$T/awg-data/awg0.conf")" "AllowedIPs = 10.31.0.3/32"
}
test_add_static_ip_held_by_other() {
	installed "a"
	set_env_key STATIC_CLIENTS "b/android=10.30.0.2" "$T/vpn.env"
	assert_fails_with "'a/android' has it" cmd_add b
	assert_fails peer_exists b/android
}
test_add_batch_without_room_writes_nothing() {
	fresh
	cp "$T/vpn.env.example" "$T/vpn.env"
	set_env_key USERS "a" "$T/vpn.env"
	set_env_key DEVICES android "$T/vpn.env"
	set_env_key VPN_SUBNET 10.30.0.0/29 "$T/vpn.env"
	cmd_install >/dev/null 2>&1
	FAKE_CONTAINER_STATE=running
	assert_fails_with "no free IP" cmd_add b c d e f
	assert_fails peer_exists b/android
	[[ ! -e "$T/clients/b/android.conf" ]] || fail "profile of b written"
}
test_revoke_lists_every_bad_name() {
	installed "phone"
	assert_fails_with "'a;id'" cmd_revoke 'a;id' '$(id)'
	assert_fails_with "'\$(id)'" cmd_revoke 'a;id' '$(id)'
}
test_list_when_container_down() {
	installed "phone"
	set -o pipefail
	FAKE_EXEC_RC=1 cmd_list >"$T/out" 2>&1
	assert_contains "$(<"$T/out")" "phone"
}
test_up_quiet_when_nothing_changed() {
	installed "phone"
	cmd_up >"$T/out" 2>&1
	assert_not_contains "$(<"$T/out")" "./awgvpn add"
}
test_up_repairs_jmax_after_mtu_change() {
	local before
	installed "phone"
	sed -i 's/^Jmax=.*/Jmax=1350/' "$T/awg-data/obfs.env"
	before="$(grep -Ev '^J' "$T/awg-data/obfs.env")"
	cmd_up >"$T/out" 2>&1
	obfs_check "$T/awg-data/obfs.env" 1280
	assert_eq "$(grep -Ev '^J' "$T/awg-data/obfs.env")" "$before"
	assert_contains "$(<"$T/out")" "./awgvpn add phone/android"
}
test_up_rollback_exit_1() {
	local rc=0
	installed "phone"
	set_env_key VPN_MTU 1380 "$T/vpn.env"
	(FAKE_HEALTH=unhealthy cmd_up) >"$T/out" 2>&1 || rc=$?
	assert_eq "$rc" "1"
	assert_contains "$(<"$T/out")" "the server runs the previous ones"
}

# --- list, status, rotate, upgrade, uninstall ---

# dump_fixture — `awg show awg0 dump` with phone seen 180 s ago and win 181 s.
dump_fixture() {
	local now="$1"
	printf 'srvkey\tsrvpub\t51820\toff\n'
	printf '%s\t%s\t198.51.100.9:4000\t10.30.0.2/32\t%s\t1000\t2000\t25\n' "$(peer_pub phone/android)" "$(peer_psk phone/android)" $((now - 180))
	printf '%s\t%s\t(none)\t10.30.0.3/32\t%s\t0\t0\t25\n' "$(peer_pub win/android)" "$(peer_psk win/android)" $((now - 181))
}

test_list_maps_pubkey_to_name() {
	installed "phone win"
	AWGVPN_NOW=1800000000
	FAKE_EXEC_OUT="$(dump_fixture "$AWGVPN_NOW")"
	export FAKE_EXEC_OUT AWGVPN_NOW
	cmd_list >"$T/out"
	assert_contains "$(<"$T/out")" "phone"
	assert_contains "$(<"$T/out")" "10.30.0.2"
	assert_contains "$(<"$T/out")" "win"
}
test_list_connected_180s() {
	installed "phone win"
	AWGVPN_NOW=1800000000
	FAKE_EXEC_OUT="$(dump_fixture "$AWGVPN_NOW")"
	export FAKE_EXEC_OUT AWGVPN_NOW
	cmd_list >"$T/out"
	assert_contains "$(grep '^phone' "$T/out")" "connected"
	assert_not_contains "$(grep '^win' "$T/out")" "connected"
}
test_list_never() {
	installed "phone"
	FAKE_EXEC_OUT="$(printf 'k\tp\t51820\toff\n%s\t%s\t(none)\t10.30.0.2/32\t0\t0\t0\t25\n' "$(peer_pub phone/android)" x)"
	export FAKE_EXEC_OUT
	assert_contains "$(cmd_list)" "never"
}
test_status_shows_backend() {
	installed "phone"
	FAKE_EXEC_OUT="4: awg0: <POINTOPOINT> mtu 1280 tun"
	export FAKE_EXEC_OUT
	assert_contains "$(cmd_status)" "amneziawg-go"
	FAKE_EXEC_OUT="4: awg0: <POINTOPOINT> mtu 1280 amneziawg"
	assert_contains "$(cmd_status)" "kernel"
}
test_rotate_new_params_and_profiles() {
	local h1 conf
	installed "phone win"
	h1="$(obfs_get "$T/awg-data/obfs.env" H1)"
	conf="$(<"$T/clients/phone/android.conf")"
	cmd_rotate >/dev/null 2>&1
	[[ "$(obfs_get "$T/awg-data/obfs.env" H1)" != "$h1" ]] || fail "H1 unchanged"
	[[ "$(<"$T/clients/phone/android.conf")" != "$conf" ]] || fail "phone.conf unchanged"
	assert_contains "$(<"$T/clients/win/android.conf")" "H1 = $(obfs_get "$T/awg-data/obfs.env" H1)"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "--force-recreate"
}
test_rotate_rollback() {
	local obfs conf srv rc=0
	installed "phone"
	obfs="$(<"$T/awg-data/obfs.env")"
	conf="$(<"$T/clients/phone/android.conf")"
	srv="$(<"$T/awg-data/awg0.conf")"
	(FAKE_HEALTH=unhealthy cmd_rotate) >"$T/out" 2>&1 || rc=$?
	assert_eq "$rc" "1"
	assert_eq "$(<"$T/awg-data/obfs.env")" "$obfs"
	assert_eq "$(<"$T/clients/phone/android.conf")" "$conf"
	assert_eq "$(<"$T/awg-data/awg0.conf")" "$srv"
}
test_rotate_rollback_when_container_down() {
	local obfs conf rc=0
	installed "phone"
	obfs="$(<"$T/awg-data/obfs.env")"
	conf="$(<"$T/clients/phone/android.conf")"
	(FAKE_CONTAINER_STATE=exited FAKE_HEALTH=unhealthy cmd_rotate) >"$T/out" 2>&1 || rc=$?
	assert_eq "$rc" "1"
	assert_eq "$(<"$T/awg-data/obfs.env")" "$obfs"
	assert_eq "$(<"$T/clients/phone/android.conf")" "$conf"
	assert_contains "$(<"$T/out")" "restored the previous ones"
}
test_rotate_removes_backup() {
	installed "phone"
	cmd_rotate >/dev/null 2>&1
	[[ ! -e "$T/awg-data/rotate.bak" ]] || fail "rotate.bak left with old private keys"
}
test_upgrade_shows_latest() {
	installed ""
	FAKE_CURL_OUT=$'[\n  {\n    "name": "v9.9.1",\n    "zipball_url": "x"\n  },\n  {\n    "name": "v9.9.0"\n  }\n]'
	export FAKE_CURL_OUT
	cmd_upgrade >"$T/out"
	assert_contains "$(<"$T/out")" "v3.1.20261116"
	assert_contains "$(<"$T/out")" "v9.9.1"
	assert_not_contains "$(<"$T/out")" "v9.9.0"
}
test_upgrade_rejects_bad_tag() {
	local before
	installed ""
	before="$(<"$T/vpn.env")"
	assert_fails_with "tag" cmd_upgrade 3.1 v3.1.20260812
	assert_eq "$(<"$T/vpn.env")" "$before"
}
test_upgrade_writes_and_recreates() {
	installed "phone"
	FAKE_IMAGE_RC=1 cmd_upgrade v3.2.0 v3.2.1 >/dev/null 2>&1
	assert_contains "$(<"$T/vpn.env")" "AMNEZIAWG_GO_VERSION=v3.2.0"
	assert_contains "$(<"$T/vpn.env")" "AMNEZIAWG_TOOLS_VERSION=v3.2.1"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" " build"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "--force-recreate"
}
test_upgrade_failure_restores_versions() {
	local rc=0
	installed "phone"
	(FAKE_HEALTH=unhealthy cmd_upgrade v3.2.0 v3.2.1) >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1"
	assert_contains "$(<"$T/vpn.env")" "AMNEZIAWG_GO_VERSION=v3.1.20261116"
}
test_upgrade_restores_versions_when_container_down() {
	local rc=0
	installed "phone"
	(FAKE_CONTAINER_STATE=exited FAKE_HEALTH=unhealthy cmd_upgrade v9.9 v9.9) >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1"
	assert_contains "$(<"$T/vpn.env")" "AMNEZIAWG_GO_VERSION=v3.1.20261116"
	assert_contains "$(<"$T/vpn.env")" "AMNEZIAWG_TOOLS_VERSION=v3.1.20260812"
}
test_down_runs_compose_down_with_vpn_env() {
	local out
	installed "phone"
	: >"$FAKE_DOCKER_LOG"
	out="$(cmd_down 2>&1)"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "--env-file $T/vpn.env"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "docker-compose.yml down"
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "image rm"
	assert_contains "$out" "./awgvpn up"
	assert_file "$T/awg-data/obfs.env"
	assert_file "$T/awg-data/server.key"
	assert_file "$T/clients/phone/android.conf"
}
test_down_fails_when_compose_fails() {
	local rc=0
	installed "phone"
	(FAKE_DOCKER_RC=1 cmd_down) >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1"
}
test_down_refuses_when_not_installed() {
	local rc=0
	fresh
	(cmd_down) >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1"
	[[ ! -s "$FAKE_DOCKER_LOG" ]] || fail "docker called: $(<"$FAKE_DOCKER_LOG")"
}
test_up_after_down_starts_the_container() {
	installed "phone"
	cmd_down >/dev/null 2>&1
	: >"$FAKE_DOCKER_LOG"
	FAKE_CONTAINER_STATE=missing cmd_up >/dev/null 2>&1
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "docker-compose.yml up -d"
}
test_uninstall_keeps_data() {
	installed "phone"
	cmd_uninstall >/dev/null 2>&1
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "rm -f amneziawg"
	assert_file "$T/awg-data/obfs.env"
	assert_file "$T/clients/phone/android.conf"
}
test_uninstall_purge_removes_data() {
	installed "phone"
	cmd_uninstall --purge >/dev/null 2>&1
	[[ ! -e "$T/awg-data" && ! -e "$T/clients" ]] || fail "data left"
}
test_uninstall_never_touches_openvpn() {
	installed "phone"
	FAKE_IMAGE_LS=$'local/amneziawg:v3.1.20261116-v3.1.20260812\nlocal/ovpn:2.7.9'
	export FAKE_IMAGE_LS
	cmd_uninstall --purge >/dev/null 2>&1
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "openvpn"
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "local/ovpn"
}
test_up_failure_changes_no_address() {
	local rc=0 before
	installed "phone win"
	before="$(data_snapshot)"
	set_env_key VPN_SUBNET 10.31.0.0/30 "$T/vpn.env"
	(cmd_up) >"$T/out" 2>&1 || rc=$?
	assert_eq "$rc" "1"
	assert_contains "$(<"$T/out")" "no free IP"
	assert_contains "$(<"$T/out")" "nothing was changed"
	set_env_key VPN_SUBNET 10.30.0.0/24 "$T/vpn.env"
	assert_eq "$(data_snapshot)" "$before"
}
# up_plain — cmd_up as a plain command, never in a condition context, so
# errexit inside it behaves as under ./awgvpn. Status in $T/rc.
up_plain() {
	set +e
	(cmd_up) >"$T/out" 2>&1
	printf '%s' "$?" >"$T/rc"
	set -e
}
test_up_failure_without_die_changes_nothing() {
	local before
	installed "phone win"
	before="$(data_snapshot)"
	set_env_key VPN_SUBNET 10.31.0.0/24 "$T/vpn.env"
	# shellcheck disable=SC2329 # called by cmd_up
	issue_users() { false; touch "$T/after"; }
	up_plain
	assert_eq "$(<"$T/rc")" "1"
	[[ ! -e "$T/after" ]] || fail "ran past a failing command"
	set_env_key VPN_SUBNET 10.30.0.0/24 "$T/vpn.env"
	assert_eq "$(data_snapshot)" "$before"
}
test_up_apply_failure_restores_addresses_and_obfs() {
	local before
	installed "phone win"
	sed -i 's/^Jmax=.*/Jmax=1350/' "$T/awg-data/obfs.env"
	before="$(data_snapshot)"
	set_env_key VPN_SUBNET 10.31.0.0/24 "$T/vpn.env"
	FAKE_HEALTH=unhealthy up_plain
	assert_eq "$(<"$T/rc")" "1"
	set_env_key VPN_SUBNET 10.30.0.0/24 "$T/vpn.env"
	assert_eq "$(data_snapshot)" "$before"
}
test_up_recovers_interrupted_run() {
	local before
	installed "phone win"
	before="$(data_snapshot)"
	mkdir -m 700 "$T/awg-data/up.bak"
	cp -pr "$T/awg-data/peers" "$T/awg-data/up.bak/peers"
	cp -pr "$T/clients" "$T/awg-data/up.bak/clients"
	cp -p "$T/awg-data/obfs.env" "$T/awg-data/up.bak/obfs.env"
	write_secret "$T/awg-data/peers/phone/android.ip" 10.30.0.77
	up_plain
	assert_eq "$(<"$T/rc")" "0"
	assert_contains "$(<"$T/out")" "interrupted"
	assert_eq "$(peer_ip phone/android)" "10.30.0.2"
	[[ ! -e "$T/awg-data/up.bak" ]] || fail "up.bak left"
}
test_up_keeps_errexit_off_for_caller() {
	installed "phone"
	set +e
	cmd_up >/dev/null 2>&1
	[[ $- != *e* ]] || fail "cmd_up switched errexit on for its caller"
	set -e
}
