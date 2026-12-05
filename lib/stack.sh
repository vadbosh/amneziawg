#!/usr/bin/env bash
# The container: Docker install, image build, start, live peer sync and
# recreate with rollback. Never touches any other container.

CONTAINER=amneziawg
CONF_IN_CONTAINER=/etc/amneziawg/awg0.conf

# compose <args…> — docker compose bound to ROOT_DIR and vpn.env. Compose
# interpolates ${...} from --env-file and the shell; exported values win.
compose() {
	docker compose --project-directory "${ROOT_DIR:?ROOT_DIR not set}" \
		--env-file "$ROOT_DIR/vpn.env" -f "$ROOT_DIR/docker-compose.yml" "$@"
}

# install_docker — Docker CE and the compose plugin from download.docker.com.
install_docker() {
	local id codename
	# shellcheck source=/dev/null
	id="$(. /etc/os-release && echo "${ID:-}")"
	# shellcheck source=/dev/null
	codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-}")"
	[[ -n "$id" && -n "$codename" ]] || die "Cannot read ID and VERSION_CODENAME from /etc/os-release — install Docker manually"
	log "Installing Docker"
	apt-get update
	apt-get install -y ca-certificates curl gnupg
	install -m 0755 -d /etc/apt/keyrings
	curl -4fsSL "https://download.docker.com/linux/$id/gpg" | gpg --batch --yes --dearmor -o /etc/apt/keyrings/docker.gpg
	chmod a+r /etc/apt/keyrings/docker.gpg
	echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/$id $codename stable" >/etc/apt/sources.list.d/docker.list
	apt-get update
	apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
	systemctl enable --now docker
}

# docker_ensure — install Docker when `docker compose` is missing.
docker_ensure() {
	docker compose version >/dev/null 2>&1 || install_docker
}

# image_ensure — build the image when these versions have none yet.
image_ensure() {
	if ! docker image inspect "$(image_tag)" >/dev/null 2>&1; then
		log "Building $(image_tag) (several minutes)"
		compose build
	fi
}

container_state() { docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null || true; }

# health_wait — poll health until healthy, for ${AWGVPN_HEALTH_TIMEOUT:-60}
# seconds. Returns 1 with the reason in HEALTH_MSG.
health_wait() {
	local limit="${AWGVPN_HEALTH_TIMEOUT:-60}" start=$SECONDS status=""
	HEALTH_MSG=""
	while :; do
		status="$(docker inspect -f '{{.State.Health.Status}}' "$CONTAINER" 2>/dev/null || true)"
		case "$status" in
		healthy) return 0 ;;
		unhealthy)
			HEALTH_MSG="Container $CONTAINER is unhealthy — see: docker logs $CONTAINER"
			return 1
			;;
		esac
		if ((SECONDS - start >= limit)); then
			HEALTH_MSG="Container $CONTAINER not healthy after ${limit}s (status: ${status:-none}) — see: docker logs $CONTAINER"
			return 1
		fi
		sleep 1
	done
}

# stack_syncconf — apply the peers of awg0.conf without a restart. awg
# syncconf exits 0 on empty input and then drops every peer, so the stripped
# config must be non-empty before it is applied.
stack_syncconf() {
	docker exec "$CONTAINER" bash -c \
		"set -e; f=\$(mktemp); awg-quick strip $CONF_IN_CONTAINER >\"\$f\"; test -s \"\$f\"; awg syncconf awg0 \"\$f\"; rm -f \"\$f\"" ||
		die "awg syncconf failed — see: docker logs $CONTAINER"
}

# stack_recreate — recreate the container and wait for it to be healthy.
stack_recreate() {
	compose up -d --force-recreate && health_wait
}

# stack_up — `compose up -d` and wait for health. Returns 1 with the reason
# in HEALTH_MSG.
stack_up() {
	HEALTH_MSG=""
	if ! compose up -d; then
		HEALTH_MSG="docker compose up failed — see the output above"
		return 1
	fi
	health_wait
}

# applied_env — the compose values the running container was last brought up
# with: VPN_PORT, VPN_SUBNET and the versions. A rollback brings the container
# back with these, whatever vpn.env says now.
applied_env() { printf '%s/applied.env' "$(data_dir)"; }

applied_save() {
	local k
	(
		umask 077
		for k in VPN_PORT VPN_SUBNET AMNEZIAWG_GO_VERSION AMNEZIAWG_TOOLS_VERSION; do
			printf '%s=%s\n' "$k" "${!k:-}"
		done >"$(applied_env)"
	)
}

# compose_changed — the running container was created from another compose
# config than vpn.env gives now: a new VPN_PORT, VPN_SUBNET or image. Compared
# by the hash compose stores in the container's labels.
compose_changed() {
	local want have
	want="$(compose config --hash "$CONTAINER" 2>/dev/null | awk '{print $2}')" || true
	have="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' "$CONTAINER" 2>/dev/null)" || true
	[[ -n "$want" && "$want" != "$have" ]]
}

# stack_rollback — put the previous awg0.conf back and recreate the container
# with it and with the compose values of applied.env, when there is one.
stack_rollback() {
	local conf="$1"
	mv "$conf.prev" "$conf"
	log "Restoring the previous awg0.conf$([[ -s "$(applied_env)" ]] && echo ", port and versions")"
	if [[ -s "$(applied_env)" ]]; then
		(load_env "$(applied_env)" && stack_recreate)
	else
		stack_recreate
	fi || log "The previous settings did not come up either — see: docker logs $CONTAINER"
}

# stack_apply [--force] — write awg0.conf from the configuration and make the
# container match it: start it when it is not running; recreate it when the
# [Interface] section changed, when the compose config changed (VPN_PORT,
# VPN_SUBNET, versions) or with --force; otherwise sync the peers live. When
# a recreated container does not come up, the previous awg0.conf and compose
# values come back; a container started from stopped is stopped again. Returns
# 1 then, with the reason on stderr.
stack_apply() {
	local force=0 conf new old_iface="" had_old=0 reason why=""
	[[ "${1:-}" == --force ]] && force=1
	conf="$(data_dir)/awg0.conf"
	new="$(mktemp "$(data_dir)/awg0.conf.new.XXXXXX")"
	render_server_conf >"$new"
	chmod 600 "$new"
	if [[ -f "$conf" ]]; then
		had_old=1
		old_iface="$(conf_interface "$conf")"
		cp -p "$conf" "$conf.prev"
	fi
	mv "$new" "$conf"

	if [[ "$(container_state)" != running ]]; then
		if stack_up; then
			applied_save
			return 0
		fi
		reason="$HEALTH_MSG"
		if ((had_old)); then
			mv "$conf.prev" "$conf"
			log "Restoring the previous awg0.conf"
			# A late healthy start would run the new [Interface] against the old
			# profiles: leave the container as it was, stopped.
			compose stop >/dev/null 2>&1 || true
		fi
		log "$reason"
		return 1
	fi
	if ((force)); then
		why="forced"
	elif [[ "$(conf_interface "$conf")" != "$old_iface" ]]; then
		why="server settings changed"
	elif compose_changed; then
		why="VPN_PORT, VPN_SUBNET or versions changed"
	fi
	if [[ -n "$why" ]]; then
		log "Recreating $CONTAINER: $why"
		if ! stack_recreate; then
			reason="$HEALTH_MSG"
			((had_old)) && stack_rollback "$conf"
			log "$reason"
			return 1
		fi
		applied_save
		return 0
	fi
	# Always, not only when the file changed: a sync that failed last time
	# left the live peers behind the file.
	stack_syncconf
	applied_save
}
