#!/usr/bin/env bash
# Integration test: builds the image from the pinned tags, starts the container
# with an AWG 3.1 server config and checks the interface comes up. Needs Docker.
# Runs in a scratch copy of the build files, so the repository stays clean.
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GO_TAG="${AMNEZIAWG_GO_VERSION:-v3.1.20261116}"
TOOLS_TAG="${AMNEZIAWG_TOOLS_VERSION:-v3.1.20260812}"
PORT=51999

W="$(mktemp -d)"
dc() {
	AMNEZIAWG_GO_VERSION="$GO_TAG" AMNEZIAWG_TOOLS_VERSION="$TOOLS_TAG" \
		VPN_PORT="$PORT" VPN_SUBNET=10.30.0.0/24 \
		docker compose --project-directory "$W" -f "$W/docker-compose.yml" "$@"
}
cleanup() {
	dc down -v >/dev/null 2>&1 || true
	rm -rf "$W"
}
trap cleanup EXIT

step() { printf '== %s\n' "$*"; }
die() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

cp -r "$ROOT_DIR/Dockerfile" "$ROOT_DIR/docker-compose.yml" "$ROOT_DIR/container" "$W/"
[[ -f "$ROOT_DIR/.dockerignore" ]] && cp "$ROOT_DIR/.dockerignore" "$W/"

step "build"
dc build
IMG="local/amneziawg:${GO_TAG}-${TOOLS_TAG}"
run() { docker run --rm -i "$IMG" "$@"; }

step "binaries"
run awg --version
run amneziawg-go --version
run sh -c 'command -v awg-quick qrencode'

step "keys"
priv="$(run awg genkey)"
pub="$(printf '%s' "$priv" | run awg pubkey)"
hpk="$(run awg genkey)"
cpriv="$(run awg genkey)"
cpub="$(printf '%s' "$cpriv" | run awg pubkey)"
[[ -n "$pub" && -n "$cpub" ]] || die "empty public key"

mkdir -p "$W/awg-data"
cat >"$W/awg-data/awg0.conf" <<CONF
[Interface]
Address = 10.30.0.1/24
ListenPort = 51820
PrivateKey = $priv
MTU = 1280
S1 = 16
S2 = 16
S3 = 16
S4 = 16
H1 = 5-100000
H2 = 1073741829-1073841829
H3 = 2147483653-2147583653
H4 = 3221225477-3221325477
HeaderProtectionKey = $hpk
RandomTrailers = 1

[Peer]
PublicKey = $cpub
AllowedIPs = 10.30.0.2/32
CONF
chmod 600 "$W/awg-data/awg0.conf"

step "up"
dc up -d
for _ in $(seq 1 30); do
	h="$(docker inspect -f '{{.State.Health.Status}}' amneziawg 2>/dev/null || true)"
	[[ "$h" == healthy ]] && break
	sleep 2
done
[[ "${h:-}" == healthy ]] || {
	docker logs amneziawg >&2 || true
	die "container not healthy: ${h:-none}"
}

step "interface"
show="$(docker exec amneziawg awg show awg0)"
printf '%s\n' "$show"
[[ "$show" == *"listening port: 51820"* ]] || die "awg0 not listening on 51820"
[[ "$show" == *"$cpub"* ]] || die "peer missing"

step "syncconf"
# awg syncconf exits 0 on empty input and drops every peer, so the stripped
# config goes to a file that must be non-empty before it is applied.
docker exec amneziawg bash -c 'set -e; f=$(mktemp); awg-quick strip /etc/amneziawg/awg0.conf >"$f"; test -s "$f"; awg syncconf awg0 "$f"; rm -f "$f"' ||
	die "syncconf failed"
[[ "$(docker exec amneziawg awg show awg0 peers)" == "$cpub" ]] || die "peer lost after syncconf"

step "config hash"
# stack_apply detects a new VPN_PORT, VPN_SUBNET or image by this hash.
label="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' amneziawg)"
same="$(dc config --hash amneziawg | awk '{print $2}')"
other="$(PORT=51998 dc config --hash amneziawg | awk '{print $2}')"
printf 'label %s\nsame  %s\nport  %s\n' "$label" "$same" "$other"
[[ -n "$label" && "$same" == "$label" ]] || die "config hash differs from the container label with the same settings"
[[ "$other" != "$label" ]] || die "config hash unchanged after a port change"

printf 'PASS it_image\n'
