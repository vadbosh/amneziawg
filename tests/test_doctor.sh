#!/usr/bin/env bash
# Tests for lib/doctor.sh. Run through tests/run.sh.
# shellcheck disable=SC2034,SC2016

detect_public_ip() { printf '198.51.100.7'; }

ready() {
	ROOT_DIR="$T"
	cp "$TESTS_DIR/../vpn.env.example" "$T/vpn.env.example"
	cp "$T/vpn.env.example" "$T/vpn.env"
	set_env_key USERS "${1:-phone}" "$T/vpn.env"
	set_env_key DEVICES android "$T/vpn.env"
	FAKE_CONTAINER_STATE=exited cmd_install >/dev/null 2>&1
	: >"$FAKE_DOCKER_LOG"
}
doc() { cmd_doctor >"$T/out" 2>&1 || true; }
line() { grep -E "^(ok|warn|fail) $1:" "$T/out" || true; }

test_doctor_all_ok_exit_0() {
	ready
	AWGVPN_NOW=1800000000
	FAKE_EXEC_OUT="$(printf 'k\tp\t51820\toff\n%s\tx\t1.2.3.4:5\t10.30.0.2/32\t%s\t1\t1\t25\n' "$(peer_pub phone/android)" $((AWGVPN_NOW - 10)))"
	export AWGVPN_NOW FAKE_EXEC_OUT
	cmd_doctor >"$T/out" 2>&1 || fail "doctor failed: $(<"$T/out")"
	assert_not_contains "$(<"$T/out")" "fail "
}
test_doctor_exit_1_on_fail() {
	local rc=0
	ready
	FAKE_CONTAINER_STATE=exited cmd_doctor >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1"
}
test_doctor_env_bad() {
	ready
	set_env_key MODE bogus "$T/vpn.env"
	doc
	assert_contains "$(line env)" "fail env"
}
test_doctor_mode_routes_in_full() {
	ready
	set_env_key VPN_ROUTES 10.0.0.0/8 "$T/vpn.env"
	doc
	assert_contains "$(line mode)" "warn mode"
}
test_doctor_container_down() {
	ready
	FAKE_CONTAINER_STATE=exited doc
	assert_contains "$(line container)" "fail container"
	assert_contains "$(<"$T/out")" "./awgvpn up"
}
test_doctor_container_unhealthy() {
	ready
	FAKE_HEALTH=unhealthy doc
	assert_contains "$(line container)" "fail container"
}
test_doctor_backend() {
	ready
	FAKE_EXEC_OUT="awg0: tun"
	export FAKE_EXEC_OUT
	doc
	assert_contains "$(line backend)" "ok backend: amneziawg-go"
}
test_doctor_obfs_bad() {
	ready
	sed -i 's/^S2=.*/S2=5/' "$T/awg-data/obfs.env"
	doc
	assert_contains "$(line obfs)" "fail obfs"
}
test_doctor_profile_mismatch() {
	ready
	sed -i 's/^H1 = .*/H1 = 5-6/' "$T/clients/phone/android.conf"
	doc
	assert_contains "$(line profiles)" "fail profiles"
	assert_contains "$(<"$T/out")" "./awgvpn add phone/android"
}
test_doctor_profile_missing() {
	ready
	rm "$T/clients/phone/android.conf"
	doc
	assert_contains "$(line profiles)" "warn profiles"
}
test_doctor_neighbour_absent() {
	ready
	doc
	assert_contains "$(line neighbour)" "ok neighbour: no openvpn container on this host"
}
test_doctor_neighbour_overlap() {
	ready
	FAKE_PS_NAMES=openvpn FAKE_OVPN_ENV="VPN_SUBNET=10.30.0.0/16" FAKE_OVPN_PORT="1194/udp -> 0.0.0.0:1194"
	export FAKE_PS_NAMES FAKE_OVPN_ENV FAKE_OVPN_PORT
	doc
	assert_contains "$(line neighbour)" "fail neighbour"
}
test_doctor_neighbour_same_port() {
	ready
	FAKE_PS_NAMES=openvpn-udp FAKE_OVPN_ENV="VPN_SUBNET=10.250.0.0/24"
	FAKE_OVPN_PORT="1194/udp -> 0.0.0.0:$(grep '^VPN_PORT=' "$T/vpn.env" | cut -d= -f2)"
	export FAKE_PS_NAMES FAKE_OVPN_ENV FAKE_OVPN_PORT
	doc
	assert_contains "$(line neighbour)" "fail neighbour"
}
test_doctor_neighbour_ok() {
	ready
	FAKE_PS_NAMES=openvpn-udp FAKE_OVPN_ENV="VPN_SUBNET=10.250.0.0/24" FAKE_OVPN_PORT="1194/udp -> 0.0.0.0:1194"
	export FAKE_PS_NAMES FAKE_OVPN_ENV FAKE_OVPN_PORT
	doc
	assert_contains "$(line neighbour)" "ok neighbour: openvpn-udp"
}
test_doctor_port_not_published() {
	ready
	FAKE_AWG_PORT=""
	export FAKE_AWG_PORT
	doc
	assert_contains "$(line port)" "fail port"
}
test_doctor_perms() {
	ready
	chmod 644 "$T/clients/phone/android.conf"
	doc
	assert_contains "$(line perms)" "fail perms"
}
test_doctor_docker_nat_missing() {
	ready
	FAKE_IPTABLES_OUT="-P PREROUTING ACCEPT"
	export FAKE_IPTABLES_OUT
	doc
	assert_contains "$(line docker-nat)" "warn docker-nat"
}
test_doctor_docker_nat_unreadable() {
	ready
	FAKE_IPTABLES_OUT="" FAKE_IPTABLES_RC=1
	export FAKE_IPTABLES_OUT FAKE_IPTABLES_RC
	doc
	assert_contains "$(line docker-nat)" "warn docker-nat"
	assert_contains "$(line docker-nat)" "cannot read"
	assert_not_contains "$(line docker-nat)" "no DOCKER jump"
}
test_doctor_peer_outside_subnet() {
	ready "phone"
	write_secret "$T/awg-data/peers/phone/android.ip" 10.99.0.2
	doc
	assert_contains "$(line addresses)" "fail addresses"
	assert_contains "$(line addresses)" "phone"
	assert_contains "$(<"$T/out")" "./awgvpn up"
}
test_doctor_no_handshakes() {
	ready
	AWGVPN_NOW=1800000000
	FAKE_EXEC_OUT="$(printf 'k\tp\t51820\toff\n%s\tx\t(none)\t10.30.0.2/32\t0\t0\t0\t25\n' "$(peer_pub phone/android)")"
	export AWGVPN_NOW FAKE_EXEC_OUT
	doc
	assert_contains "$(line handshakes)" "warn handshakes"
	assert_contains "$(<"$T/out")" "UDP"
}
test_doctor_peer_without_address() {
	ready "phone"
	rm "$T/awg-data/peers/phone/android.ip"
	doc
	assert_contains "$(line addresses)" "fail addresses"
	assert_contains "$(line addresses)" "no address file: phone"
}
test_doctor_internal_dns_outside_routes() {
	ready
	set_env_key MODE internal "$T/vpn.env"
	set_env_key VPN_ROUTES 10.0.0.0/16 "$T/vpn.env"
	set_env_key VPN_DNS "10.0.0.2,1.1.1.1" "$T/vpn.env"
	doc
	assert_contains "$(line mode)" "warn mode"
	assert_contains "$(line mode)" "1.1.1.1"
	assert_not_contains "$(line mode)" "10.0.0.2,"
	set_env_key VPN_DNS 10.0.0.2 "$T/vpn.env"
	doc
	assert_contains "$(line mode)" "ok mode: internal"
}
