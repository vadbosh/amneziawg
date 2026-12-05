#!/usr/bin/env bash
# Tests for lib/stack.sh. Run through tests/run.sh.
# shellcheck disable=SC2034,SC2016

setup_env() {
	ROOT_DIR="$T"
	MODE=full VPN_ENDPOINT=203.0.113.5 VPN_PORT=40123 VPN_SUBNET=10.30.0.0/24
	AMNEZIAWG_GO_VERSION=v3.1.20261116 AMNEZIAWG_TOOLS_VERSION=v3.1.20260812
	AWGVPN_HEALTH_TIMEOUT=2
	validate_env
	server_keys_ensure
	obfs_generate "$VPN_MTU" HPK= >"$T/awg-data/obfs.env"
	peer_create u/phone
	touch "$T/vpn.env"
}
conf() { printf '%s/awg-data/awg0.conf' "$T"; }
# applied — the state after a first apply, with the docker log cleared.
applied() {
	setup_env
	stack_apply
	: >"$FAKE_DOCKER_LOG"
}

test_apply_first_start_ups() {
	setup_env
	FAKE_CONTAINER_STATE=exited stack_apply
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "up -d"
	assert_file "$(conf)"
	assert_eq "$(stat -c %a "$(conf)")" "600"
	assert_eq "$(<"$(conf)")" "$(render_server_conf)"
}
test_apply_peers_only_syncs() {
	applied
	peer_create u/win
	stack_apply
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "exec amneziawg"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "syncconf"
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "force-recreate"
}
test_syncconf_refuses_empty_strip() {
	applied
	peer_create u/win
	stack_apply
	assert_contains "$(<"$FAKE_DOCKER_LOG")" 'test -s'
}
test_apply_interface_recreates() {
	applied
	VPN_MTU=1380
	stack_apply
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "up -d --force-recreate"
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "syncconf"
}
test_apply_force_recreates() {
	applied
	stack_apply --force
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "--force-recreate"
}
test_apply_unchanged_reconciles() {
	applied
	stack_apply
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "up -d"
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "force-recreate"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "syncconf"
}
test_apply_not_running_failure_returns_1() {
	local old rc=0
	applied
	old="$(<"$(conf)")"
	VPN_MTU=1380
	FAKE_CONTAINER_STATE=exited FAKE_HEALTH=unhealthy stack_apply 2>"$T/err" || rc=$?
	assert_eq "$rc" "1"
	assert_eq "$(<"$(conf)")" "$old"
	assert_contains "$(<"$T/err")" "unhealthy"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "docker-compose.yml stop"
}
test_apply_rollback_restores_conf() {
	local old rc=0
	applied
	old="$(<"$(conf)")"
	VPN_MTU=1380
	FAKE_HEALTH=unhealthy stack_apply 2>"$T/err" || rc=$?
	assert_eq "$rc" "1"
	assert_eq "$(<"$(conf)")" "$old"
	assert_eq "$(grep -c -- '--force-recreate' "$FAKE_DOCKER_LOG")" "2"
	assert_contains "$(<"$T/err")" "unhealthy"
}
test_compose_uses_env_file() {
	setup_env
	compose ps
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "compose --project-directory $T --env-file $T/vpn.env -f $T/docker-compose.yml ps"
}
test_image_ensure_builds_when_missing() {
	setup_env
	FAKE_IMAGE_RC=1 image_ensure 2>/dev/null
	assert_contains "$(<"$FAKE_DOCKER_LOG")" "compose"
	assert_contains "$(<"$FAKE_DOCKER_LOG")" " build"
}
test_image_ensure_skips_when_present() {
	setup_env
	: >"$FAKE_DOCKER_LOG"
	image_ensure
	assert_not_contains "$(<"$FAKE_DOCKER_LOG")" "build"
}
