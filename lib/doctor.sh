#!/usr/bin/env bash
# awgvpn doctor — checks with an ok/warn/fail verdict, and the command that
# fixes each problem. Exit 1 when any check fails.

doc_report() {
	local c=""
	case "$1" in
	ok) c="$C_OK" ;;
	warn) c="$C_WARN" DOCTOR_WARNS=$((DOCTOR_WARNS + 1)) ;;
	fail) c="$C_BOLD$C_FAIL" DOCTOR_FAILS=$((DOCTOR_FAILS + 1)) ;;
	esac
	printf '%s%s%s %s: %s\n' "$c" "$1" "$C_RESET" "$2" "$3"
}

# doc_hint <command> [explanation] — collected, printed once after the checks.
doc_hint() {
	local h="$1" x
	[[ -z "${2:-}" ]] || h+="  # $2"
	for x in "${DOCTOR_HINTS[@]+"${DOCTOR_HINTS[@]}"}"; do
		[[ "$x" == "$h" ]] && return 0
	done
	DOCTOR_HINTS+=("$h")
}

doctor_docker() {
	if docker compose version >/dev/null 2>&1; then
		doc_report ok docker "docker compose available"
	else
		doc_report fail docker "docker compose not found"
		doc_hint "./awgvpn install" "installs Docker"
		return 1
	fi
}

# doctor_env — vpn.env present and valid; loads it into this shell. Returns
# 1 when the later checks cannot run.
doctor_env() {
	local err
	if [[ ! -f "$ROOT_DIR/vpn.env" ]]; then
		doc_report fail env "vpn.env not found"
		doc_hint "./awgvpn install"
		return 1
	fi
	if ! err="$( (
		load_env "$ROOT_DIR/vpn.env"
		validate_env
	) 2>&1)"; then
		doc_report fail env "${err##*] }"
		doc_hint "vi $ROOT_DIR/vpn.env" "then ./awgvpn up"
		return 1
	fi
	load_env "$ROOT_DIR/vpn.env"
	validate_env
	doc_report ok env "vpn.env valid"
}

doctor_users() {
	local err
	if err="$( (users_check) 2>&1)"; then
		doc_report ok users "client names valid"
	else
		doc_report fail users "${err##*] }"
	fi
}

doctor_mode() {
	local dns route outside=() inside
	if [[ "$MODE" == full && -n "$(csv_items "${VPN_ROUTES:-}")" ]]; then
		doc_report warn mode "MODE=full ignores VPN_ROUTES (all traffic goes through the VPN)"
		return 0
	fi
	# In internal mode a DNS server outside VPN_ROUTES is asked past the
	# tunnel: fine for a public resolver, useless for internal names.
	if [[ "$MODE" == internal ]]; then
		while IFS= read -r dns; do
			inside=0
			while IFS= read -r route; do
				ip_in_cidr "$dns" "$route" && inside=1
			done < <(csv_items "$VPN_ROUTES")
			((inside)) || outside+=("$dns")
		done < <(csv_items "$VPN_DNS")
		if ((${#outside[@]})); then
			doc_report warn mode "internal: VPN_DNS ${outside[*]} outside VPN_ROUTES — asked past the tunnel, internal names will not resolve through it"
			doc_hint "edit VPN_DNS or VPN_ROUTES in vpn.env, then ./awgvpn up" "see doc/mode-internal.md"
			return 0
		fi
	fi
	doc_report ok mode "$MODE"
}

doctor_installed() {
	if [[ -s "$(data_dir)/server.key" && -s "$(obfs_file)" ]]; then
		doc_report ok installed "keys and parameters in $(data_dir)"
	else
		doc_report fail installed "no server key or obfs.env in $(data_dir)"
		doc_hint "./awgvpn install"
		return 1
	fi
}

# doctor_container — returns 1 when it is not running and healthy.
doctor_container() {
	local state health
	state="$(container_state)"
	health="$(docker inspect -f '{{.State.Health.Status}}' "$CONTAINER" 2>/dev/null || true)"
	if [[ "$state" == running && "$health" == healthy ]]; then
		doc_report ok container "$CONTAINER running, healthy"
		return 0
	fi
	doc_report fail container "$CONTAINER ${state:-missing}, health ${health:-none}"
	doc_hint "./awgvpn up" "then: docker logs $CONTAINER"
	return 1
}

doctor_backend() {
	doc_report ok backend "$(backend)"
}

doctor_port() {
	if docker port "$CONTAINER" 2>/dev/null | grep -Eq ":${VPN_PORT}\$"; then
		doc_report ok port "UDP $VPN_PORT published — open it in the cloud firewall too"
	else
		doc_report fail port "UDP $VPN_PORT is not published by $CONTAINER"
		doc_hint "./awgvpn up"
	fi
}

doctor_obfs() {
	local report
	if report="$(obfs_check "$(obfs_file)" "$VPN_MTU")"; then
		doc_report ok obfs "AWG 3.1 parameters within limits"
	else
		doc_report fail obfs "$(printf '%s' "$report" | paste -sd';' -)"
		doc_hint "./awgvpn rotate" "new parameters; every client imports its new profile"
	fi
}

# doctor_profiles — every client has a profile with the server's shared
# obfuscation values.
doctor_profiles() {
	local name conf k want got bad=() missing=()
	while IFS= read -r name; do
		conf="$(clients_dir)/$name.conf"
		if [[ ! -f "$conf" ]]; then
			missing+=("$name")
			continue
		fi
		for k in $OBFS_SHARED; do
			want="$(obfs_get "$(obfs_file)" "$k")"
			got="$(sed -n "s/^$k = //p" "$conf" | head -n1)"
			if [[ "$got" != "$want" ]]; then
				bad+=("$name")
				break
			fi
		done
	done < <(peer_names)
	if ((${#bad[@]})); then
		doc_report fail profiles "obfuscation differs from the server: ${bad[*]}"
		doc_hint "./awgvpn add ${bad[*]}" "rewrite, then give the clients the new files"
	elif ((${#missing[@]})); then
		doc_report warn profiles "no profile file: ${missing[*]}"
		doc_hint "./awgvpn add ${missing[*]}"
	else
		doc_report ok profiles "every profile matches the server"
	fi
}

doctor_neighbour() {
	local names s p fails=()
	names="$(neighbour_names | paste -sd, -)"
	if [[ -z "$names" ]]; then
		doc_report ok neighbour "no openvpn container on this host"
		return 0
	fi
	while IFS= read -r s; do
		[[ -n "$s" ]] && cidr_overlap "$s" "$VPN_SUBNET" && fails+=("subnet $VPN_SUBNET overlaps OpenVPN $s")
	done < <(neighbour_subnets)
	while IFS= read -r p; do
		[[ "$p" == "$VPN_PORT" ]] && fails+=("port $VPN_PORT is OpenVPN's")
	done < <(neighbour_ports)
	if ((${#fails[@]})); then
		doc_report fail neighbour "$names: $(printf '%s; ' "${fails[@]}" | sed 's/; $//')"
		doc_hint "./awgvpn suggest" "pick another VPN_SUBNET / VPN_PORT, then ./awgvpn up and rewrite the profiles"
	else
		doc_report ok neighbour "$names: subnet $(neighbour_subnets | paste -sd, -), port $(neighbour_ports | paste -sd, -) — no clash"
	fi
}

# doctor_names — every client is a <user>/<device>. A client from before
# devices existed still works; mv files it under a user without a new key.
doctor_names() {
	local name legacy=()
	while IFS= read -r name; do
		[[ "$name" == */* ]] || legacy+=("$name")
	done < <(peer_names)
	if ((${#legacy[@]})); then
		doc_report warn names "clients without a user/device name: ${legacy[*]}"
		for name in "${legacy[@]}"; do
			doc_hint "./awgvpn mv $name <user>/<device>" "keeps the key and address; the imported profile keeps working"
		done
	else
		doc_report ok names "every client is user/device"
	fi
}

# doctor_addresses — every client address is a client address of VPN_SUBNET.
# One outside it (VPN_SUBNET changed without `up`) is never NATed out.
doctor_addresses() {
	local name ip bad=() none=()
	while IFS= read -r name; do
		ip="$(peer_ip "$name" 2>/dev/null)" || ip=""
		if [[ -z "$ip" ]]; then
			none+=("$name")
		elif ! client_ip_ok "$ip"; then
			bad+=("$name=$ip")
		fi
	done < <(peer_names)
	if ((${#none[@]})); then
		doc_report fail addresses "no address file: ${none[*]}"
		doc_hint "./awgvpn revoke ${none[*]} && ./awgvpn add ${none[*]}" "new keys and addresses; give the clients the new files"
	elif ((${#bad[@]})); then
		doc_report fail addresses "outside VPN_SUBNET $VPN_SUBNET: ${bad[*]}"
		doc_hint "./awgvpn up" "gives them addresses in VPN_SUBNET and prints the profiles to rewrite"
	else
		doc_report ok addresses "every client in $VPN_SUBNET"
	fi
}

doctor_perms() {
	local loose
	loose="$(find "$(data_dir)" "$(clients_dir)" \( -type d ! -perm 700 \) -o \( -type f -perm /077 \) 2>/dev/null | head -n3)"
	if [[ -n "$loose" ]]; then
		doc_report fail perms "readable by others: $(printf '%s' "$loose" | paste -sd' ' -)"
		doc_hint "chmod -R go= $(data_dir) $(clients_dir)"
	else
		doc_report ok perms "keys and profiles readable by root only"
	fi
}

# doctor_docker_nat — without the DOCKER jump in nat PREROUTING, the port goes
# through docker-proxy and every client shows up with a docker address.
doctor_docker_nat() {
	local rules
	if ! rules="$(iptables -t nat -S PREROUTING 2>/dev/null)"; then
		doc_report warn docker-nat "cannot read nat PREROUTING (iptables missing or not root) — not checked"
	elif grep -q -- '-j DOCKER' <<<"$rules"; then
		doc_report ok docker-nat "DOCKER jump present in nat PREROUTING"
	else
		doc_report warn docker-nat "no DOCKER jump in nat PREROUTING — a host firewall may have flushed it; clients would lose their real address"
		doc_hint "systemctl restart docker" "restores Docker's rules; check the host firewall script"
	fi
}

doctor_handshakes() {
	local now total=0 recent=0 hs
	now="${AWGVPN_NOW:-$(date +%s)}"
	while read -r _ _ hs _ _; do
		total=$((total + 1))
		((hs > 0 && now - hs <= 86400)) && recent=$((recent + 1))
	done < <(peer_rows)
	if ((total == 0)); then
		doc_report ok handshakes "no clients yet"
	elif ((recent == 0)); then
		doc_report warn handshakes "no client had a handshake in 24 h"
		doc_hint "check UDP $VPN_PORT in the cloud firewall" "if it is open and still no handshake, the network may block UDP entirely; AmneziaWG cannot pass that"
	else
		doc_report ok handshakes "$recent of $total clients seen in 24 h"
	fi
}

cmd_doctor() {
	local h
	[[ $# -eq 0 ]] || die "Usage: awgvpn doctor"
	DOCTOR_FAILS=0 DOCTOR_WARNS=0 DOCTOR_HINTS=()
	color_init
	doctor_docker || true
	if doctor_env; then
		doctor_users
		doctor_mode
		doctor_neighbour
		if doctor_installed; then
			doctor_obfs
			doctor_profiles
			doctor_names
			doctor_addresses
			doctor_perms
			if doctor_container; then
				doctor_backend
				doctor_port
				doctor_handshakes
			fi
			doctor_docker_nat
		fi
	fi
	for h in "${DOCTOR_HINTS[@]+"${DOCTOR_HINTS[@]}"}"; do
		printf 'hint: %s\n' "$h"
	done
	printf '%d fail, %d warn\n' "$DOCTOR_FAILS" "$DOCTOR_WARNS"
	((DOCTOR_FAILS == 0))
}
