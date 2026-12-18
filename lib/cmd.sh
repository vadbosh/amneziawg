#!/usr/bin/env bash
# The awgvpn commands and their dispatcher. Needs every lib/*.sh sourced and
# ROOT_DIR set (the awgvpn script does both).

AWGVPN_COMMANDS="install up add qr revoke mv list status doctor suggest rotate upgrade down uninstall"

awgvpn_usage() {
	cat <<'EOF'
Usage: awgvpn <command> [options]

Commands:
  install                   set up Docker, keys, obfuscation, the server and USERS
  up                        apply vpn.env: sync peers live, recreate on server change
  add [--reissue] <user>[/<device>]…
                            add a user (every device of DEVICES) or one device;
                            writes clients/<user>/<device>.conf and .png
  qr <user>/<device>        print the device's profile as a QR code
  revoke <user>[/<device>]… remove a user (every device) or one device at once
  mv <old> <user>/<device>  rename a client, keeping its key and address
  list                      clients: address, last handshake, traffic
  status                    container, backend, mode, versions, connected clients
  doctor                    checks with ok/warn/fail and the command that fixes each
  suggest [--write]         propose vpn.env values for this host
  rotate                    new obfuscation parameters; rewrites every profile
  upgrade [<go> <tools>]    show versions, or build and switch to the given tags
  down                      stop and remove the container; keys, profiles and
                            image stay, ./awgvpn up starts it again
  uninstall [--purge]       remove the container and image (--purge: also data)
  help                      this text

Run 'awgvpn <command> --help' for one command.
EOF
}

# awgvpn_cmd_usage <command> — usage of one command, on stdout.
awgvpn_cmd_usage() {
	case "$1" in
	install) echo "Usage: awgvpn install — needs root; safe to run again: keeps keys, parameters and profiles" ;;
	up) echo "Usage: awgvpn up — apply vpn.env; prints './awgvpn add …' when profiles must be rewritten" ;;
	add) echo "Usage: awgvpn add [--reissue] [--file <file>] <user>[/<device>]… — a user gets every device of DEVICES; --reissue makes new keys, old ones stop at once" ;;
	qr) echo "Usage: awgvpn qr <user>/<device> — print clients/<user>/<device>.conf as a QR code for WG Tunnel" ;;
	revoke) echo "Usage: awgvpn revoke <user>[/<device>]… — remove every device of a user, or one device, with keys and profiles" ;;
	mv) echo "Usage: awgvpn mv <old> <user>/<device> — rename a client; key, address and imported profile keep working" ;;
	list) echo "Usage: awgvpn list — connected means a handshake in the last 180 seconds" ;;
	status) echo "Usage: awgvpn status" ;;
	doctor) echo "Usage: awgvpn doctor — exit 1 when any check fails" ;;
	suggest) echo "Usage: awgvpn suggest [--write] — --write stores the values in vpn.env" ;;
	rotate) echo "Usage: awgvpn rotate — every client must import the rewritten profile" ;;
	upgrade) echo "Usage: awgvpn upgrade [<amneziawg-go tag> <amneziawg-tools tag>]" ;;
	down) echo "Usage: awgvpn down — docker compose down with vpn.env; keeps keys, profiles and the image; ./awgvpn up starts it again" ;;
	uninstall) echo "Usage: awgvpn uninstall [--purge] — --purge also deletes awg-data/ and clients/" ;;
	esac
}

awgvpn_dispatch() {
	local cmd="${1:-}" fn
	if [[ -z "$cmd" ]]; then
		awgvpn_usage >&2
		return 2
	fi
	shift
	case "$cmd" in
	help | -h | --help)
		awgvpn_usage
		return 0
		;;
	esac
	if [[ " $AWGVPN_COMMANDS " != *" $cmd "* ]]; then
		printf 'Unknown command: %s\n\n' "$cmd" >&2
		awgvpn_usage >&2
		return 2
	fi
	if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
		awgvpn_cmd_usage "$cmd"
		return 0
	fi
	fn="cmd_${cmd//-/_}"
	declare -F "$fn" >/dev/null || die "awgvpn $cmd is not implemented yet"
	"$fn" "$@"
}

# --- helpers shared by the commands ---

clients_dir() { printf '%s/clients' "$ROOT_DIR"; }
state_file() { printf '%s/profile.state' "$(data_dir)"; }

# load_config — vpn.env loaded, names checked, values validated.
load_config() {
	[[ -f "$ROOT_DIR/vpn.env" ]] || die "vpn.env not found — run ./awgvpn install"
	load_env "$ROOT_DIR/vpn.env"
	users_check
	validate_env
}

# require_installed — keys and parameters exist.
require_installed() {
	[[ -s "$(data_dir)/server.key" && -s "$(obfs_file)" ]] ||
		die "awgvpn is not installed here — run ./awgvpn install"
}

state_save() {
	(
		umask 077
		profile_state >"$(state_file)"
	)
}

# profile_write <name> — clients/<user>/<device>.conf and, when it fits, a QR
# code next to it as .png. A profile too large for a QR code keeps only the
# .conf. Both directories are 700.
profile_write() {
	local name="$1" dir conf png
	dir="$(clients_dir)"
	mkdir -p "$dir"
	chmod 700 "$dir"
	if [[ "$name" == */* ]]; then
		mkdir -p "$dir/${name%/*}"
		chmod 700 "$dir/${name%/*}"
	fi
	conf="$dir/$name.conf"
	png="$dir/$name.png"
	(
		umask 077
		render_client_conf "$name" >"$conf"
		if docker run --rm -i "$(image_tag)" qrencode -t png -o - <"$conf" >"$png.tmp" 2>/dev/null && [[ -s "$png.tmp" ]]; then
			mv "$png.tmp" "$png"
		else
			rm -f "$png.tmp" "$png"
			log "warn: $name: profile too large for a QR code, use $conf"
		fi
	)
}

# static_reconcile — give each client its STATIC_CLIENTS address when it has
# another one. Dies when the address belongs to a different client.
static_reconcile() {
	local name want
	while IFS= read -r name; do
		want="$(static_ip_of "$name")"
		[[ -n "$want" && "$want" != "$(peer_ip "$name")" ]] || continue
		static_holder_check "$name" "$want"
		write_secret "$(peers_dir)/$name.ip" "$want"
		log "$name: address changed to $want"
	done < <(peer_names)
}

# subnet_reconcile — a new address for each client whose address is no longer
# a client address of VPN_SUBNET (after a VPN_SUBNET change). Runs after
# static_reconcile, so STATIC_CLIENTS addresses are already in place.
subnet_reconcile() {
	local name ip
	while IFS= read -r name; do
		client_ip_ok "$(peer_ip "$name")" && continue
		ip="$(peer_next_ip "$name")" || exit 1
		write_secret "$(peers_dir)/$name.ip" "$ip"
		log "$name: address changed to $ip"
	done < <(peer_names)
}

# issue_users — create the clients of USERS and USERS_FILE that do not exist.
issue_users() {
	local name
	while IFS= read -r name; do
		[[ -n "$name" ]] || continue
		peer_exists "$name" && continue
		peer_create "$name"
		profile_write "$name"
		log "Added $name: $(clients_dir)/$name.conf"
	done < <(config_peers)
}

# profile_delete <name> — the profile and QR code of a client, and the user's
# directory in clients/ with its last device.
profile_delete() {
	rm -f "$(clients_dir)/$1.conf" "$(clients_dir)/$1.png"
	[[ "$1" != */* ]] || rmdir "$(clients_dir)/${1%/*}" 2>/dev/null || true
}

# bare_name_check <arg>… — dies when a bare name is both a client from before
# devices existed and a user with devices: the command cannot tell which one
# is meant, and guessing would cut off, or leave on, the wrong keys.
bare_name_check() {
	local arg
	for arg in "$@"; do
		[[ "$arg" != */* ]] && peer_exists "$arg" && [[ -n "$(user_peers "$arg")" ]] &&
			die "'$arg' is both a client from before devices existed and a user with devices — rename the old one first: ./awgvpn mv $arg $arg/<device>"
	done
	return 0
}

# expand_clients <arg>… — each <user>/<device> as is; a bare name that is a
# client from before devices existed as is; each other <user> as every device
# of DEVICES. Call after load_config and bare_name_check.
expand_clients() {
	local arg device
	for arg in "$@"; do
		if [[ "$arg" == */* ]] || peer_exists "$arg"; then
			printf '%s\n' "$arg"
		else
			while IFS= read -r device; do
				printf '%s/%s\n' "$arg" "$device"
			done < <(csv_items "$DEVICES")
		fi
	done | awk '!seen[$0]++'
}

# client_arg_ok <arg> — a user name or a <user>/<device>.
client_arg_ok() {
	if [[ "$1" == */* ]]; then valid_peer "$1"; else valid_name "$1"; fi
}

# obfs_ensure — create obfs.env once.
obfs_ensure() {
	local f key
	f="$(obfs_file)"
	[[ -s "$f" ]] && return 0
	key="$(awg_tool genkey)"
	[[ -n "$key" ]] || die "awg genkey returned nothing"
	(
		umask 077
		obfs_generate "$VPN_MTU" "$key" >"$f"
	)
}

# print_rewrite_hint <changes> — the add command for the changed profiles.
print_rewrite_hint() {
	local names
	[[ -n "$1" ]] || return 0
	if [[ "$1" == all ]]; then
		names="$(peer_names | paste -sd' ' -)"
	else
		names="$(printf '%s\n' "$1" | paste -sd' ' -)"
	fi
	[[ -n "$names" ]] || return 0
	printf 'Profiles depend on what changed. Rewrite them and give the clients the new files:\n  ./awgvpn add %s\n' "$names"
}

# --- commands ---

cmd_install() {
	local env="$ROOT_DIR/vpn.env"
	docker_ensure
	if [[ ! -f "$env" ]]; then
		cp "$ROOT_DIR/vpn.env.example" "$env"
		log "Created $env from vpn.env.example"
	fi
	load_env "$env"
	users_check
	env_fill_empty "$env"
	validate_env
	image_ensure
	server_keys_ensure
	obfs_ensure
	issue_users
	stack_apply || die "The server did not come up — see: docker logs $CONTAINER"
	state_save
	printf 'Installed. Server %s:%s/udp — open UDP %s in the cloud firewall.\n' "$VPN_ENDPOINT" "$VPN_PORT" "$VPN_PORT"
	printf 'Profiles: %s/ (QR code: ./awgvpn qr <user>/<device>)\n' "$(clients_dir)"
}

# up_snapshot <bak> — copy peers/, clients/ and obfs.env to <bak>.
up_snapshot() {
	mkdir -m 700 "$1"
	[[ -d "$(peers_dir)" ]] && cp -pr "$(peers_dir)" "$1/peers"
	[[ -d "$(clients_dir)" ]] && cp -pr "$(clients_dir)" "$1/clients"
	cp -p "$(obfs_file)" "$1/obfs.env"
}

# up_restore <bak> — put peers/, clients/ and obfs.env back from <bak> and
# delete it. Dies, keeping <bak>, when a copy fails.
up_restore() {
	local bak="$1"
	{
		rm -rf "$(peers_dir)" "$(clients_dir)" &&
			{ [[ ! -d "$bak/peers" ]] || cp -pr "$bak/peers" "$(peers_dir)"; } &&
			{ [[ ! -d "$bak/clients" ]] || cp -pr "$bak/clients" "$(clients_dir)"; } &&
			{ [[ ! -f "$bak/obfs.env" ]] || cp -p "$bak/obfs.env" "$(obfs_file)"; } &&
			rm -rf "$bak"
	} || die "Could not restore from $bak — copy peers/, clients/ and obfs.env back from it by hand"
}

cmd_up() {
	local changes report bak rc errexit=0
	require_installed
	load_config
	image_ensure
	# Every change up makes on disk is all or nothing: addresses, new clients,
	# junk parameters. A step that dies, a server that does not come up, or an
	# interrupt puts peers/, clients/ and obfs.env back; otherwise the next add
	# or revoke would apply them and save the state, and the rewrite hint would
	# be lost. A backup left by an interrupted run is restored first.
	bak="$(data_dir)/up.bak"
	if [[ -d "$bak" ]]; then
		log "Restoring the files of an interrupted up from $bak"
		up_restore "$bak"
	fi
	up_snapshot "$bak"
	trap 'up_restore "'"$bak"'"; exit 130' INT TERM
	# Not `if ! ( … )`: a condition switches errexit off inside the subshell.
	[[ $- == *e* ]] && errexit=1
	set +e
	(
		set -e
		static_reconcile
		subnet_reconcile
		issue_users
		if report="$(obfs_check "$(obfs_file)" "$VPN_MTU")"; then :; elif [[ "$report" == *Jmax* ]]; then
			obfs_regen_junk "$(obfs_file)" "$VPN_MTU"
			log "Jmax was not below VPN_MTU=$VPN_MTU — new Jc, Jmin, Jmax for the profiles"
		fi
	)
	rc=$?
	((errexit)) && set -e
	if ((rc != 0)); then
		trap - INT TERM
		up_restore "$bak"
		die "up stopped — nothing was changed"
	fi
	if ! stack_apply; then
		trap - INT TERM
		up_restore "$bak"
		die "The new settings did not come up — the server runs the previous ones; fix vpn.env and run ./awgvpn up again"
	fi
	trap - INT TERM
	rm -rf "$bak"
	changes="$(profile_changes "$(state_file)")"
	state_save
	print_rewrite_hint "$changes"
}

cmd_add() {
	local reissue=0 file="" names=() errs=() name c rc errexit=0
	local -A created=()
	while (($#)); do
		case "$1" in
		--reissue) reissue=1 ;;
		--file)
			[[ -n "${2:-}" ]] || die "--file needs a file"
			file="$2"
			shift
			;;
		-*) die "Unknown option: $1" ;;
		*) names+=("$1") ;;
		esac
		shift
	done
	for name in "${names[@]+"${names[@]}"}"; do
		client_arg_ok "$name" || errs+=("'$name'")
	done
	if [[ -n "$file" ]]; then
		[[ -f "$file" && -r "$file" ]] || die "File not found or not readable: $file"
		mapfile -t -O "${#errs[@]}" errs < <(users_file_errors "$file")
		mapfile -t -O "${#names[@]}" names < <(users_file_names "$file" | cut -f2)
	fi
	((${#errs[@]} == 0)) || names_die "${errs[@]}"
	((${#names[@]})) || die "Usage: awgvpn add [--reissue] [--file <file>] <user>[/<device>]…"
	require_installed
	load_config
	bare_name_check "${names[@]}"
	mapfile -t names < <(expand_clients "${names[@]}")
	# Every new client gets its address before any profile is written: when
	# one does not fit, the ones created by this call are removed again.
	for name in "${names[@]}"; do
		peer_exists "$name" && continue
		# Not `if ! ( … )`: a condition switches errexit off inside the subshell.
		[[ $- == *e* ]] && errexit=1
		set +e
		(
			set -e
			peer_create "$name"
		)
		rc=$?
		((errexit)) && set -e
		if ((rc != 0)); then
			for c in "${!created[@]}" "$name"; do peer_delete "$c"; done
			die "Nothing was added"
		fi
		created[$name]=1
	done
	for name in "${names[@]}"; do
		if ((reissue)) && [[ -z "${created[$name]+x}" ]]; then
			peer_rekey "$name"
		fi
		profile_write "$name"
		printf '%s: %s/%s.conf\n' "$name" "$(clients_dir)" "$name"
	done
	stack_apply || die "The server did not take the change — kept the previous config"
	state_save
}

cmd_qr() {
	local name="${1:-}" conf
	[[ -n "$name" ]] || die "Usage: awgvpn qr <user>/<device>"
	valid_peer "$name" || valid_name "$name" || die "invalid client '$name'"
	[[ "$name" == */* || -f "$(clients_dir)/$name.conf" ]] ||
		die "qr needs one device: user/device, for example $name/$(csv_items "${DEVICES:-$AWGVPN_DEFAULT_DEVICES}" | head -n1)"
	conf="$(clients_dir)/$name.conf"
	[[ -f "$conf" ]] || die "unknown client: $name (no $conf)"
	load_config
	docker run --rm -i "$(image_tag)" qrencode -t ansiutf8 <"$conf"
}

cmd_revoke() {
	local name arg errs=() msg found=()
	(($#)) || die "Usage: awgvpn revoke <user>[/<device>]…"
	for name in "$@"; do
		client_arg_ok "$name" || errs+=("'$name'")
	done
	if ((${#errs[@]})); then
		msg="$(printf '%s; ' "${errs[@]}")"
		die "Invalid client names, nothing was revoked ($NAME_RULE): ${msg%; }"
	fi
	require_installed
	load_config
	bare_name_check "$@"
	# <user>/<device> is one device; a bare name is a client from before
	# devices existed when there is one, else every device of that user.
	for arg in "$@"; do
		if [[ "$arg" == */* ]] || peer_exists "$arg"; then
			peer_exists "$arg" || die "unknown client: $arg — nothing was revoked"
			found+=("$arg")
		else
			mapfile -t -O "${#found[@]}" found < <(user_peers "$arg")
			[[ -n "$(user_peers "$arg")" ]] || die "unknown client: $arg — nothing was revoked"
		fi
	done
	for name in "${found[@]}"; do
		peer_exists "$name" || continue
		peer_delete "$name"
		profile_delete "$name"
		printf 'Revoked %s\n' "$name"
	done
	stack_apply || die "The server did not take the change — kept the previous config"
	state_save
}

# cmd_mv <old> <user>/<device> — rename a client. The key, the preshared key
# and the address stay, so a profile already imported on the device keeps
# working; the profile file is written under the new name.
cmd_mv() {
	local old="${1:-}" new="${2:-}" f want
	[[ -n "$old" && -n "$new" && $# -eq 2 ]] || die "Usage: awgvpn mv <old> <user>/<device>"
	valid_peer "$old" || valid_name "$old" || die "invalid client '$old'"
	valid_peer "$new" || die "the new name must be user/device, got '$new'"
	require_installed
	load_config
	peer_exists "$old" || die "unknown client: $old"
	peer_exists "$new" && die "client '$new' exists"
	# Every file is checked before the first one moves: a client split
	# between two names would be lost to both.
	for f in key pub psk ip; do
		[[ -f "$(peers_dir)/$old.$f" ]] || die "$(peers_dir)/$old.$f is missing — nothing was renamed"
		[[ ! -e "$(peers_dir)/$new.$f" ]] || die "$(peers_dir)/$new.$f exists — nothing was renamed"
	done
	want="$(static_ip_of "$new")"
	[[ -z "$want" || "$want" == "$(peer_ip "$old")" ]] ||
		log "warn: STATIC_CLIENTS gives $new $want, it keeps $(peer_ip "$old") for now — the next up moves it and asks to rewrite the profile"
	secure_dirs
	mkdir -p "$(peers_dir)/${new%/*}"
	chmod 700 "$(peers_dir)/${new%/*}"
	for f in key pub psk ip; do
		mv "$(peers_dir)/$old.$f" "$(peers_dir)/$new.$f"
	done
	[[ "$old" != */* ]] || rmdir "$(peers_dir)/${old%/*}" 2>/dev/null || true
	profile_delete "$old"
	profile_write "$new"
	printf 'Renamed %s to %s: %s/%s.conf\n' "$old" "$new" "$(clients_dir)" "$new"
	stack_apply || die "Renamed on disk, but the server did not take it — run ./awgvpn up"
	state_save
}

# awg_dump — `awg show awg0 dump` from the container.
awg_dump() { docker exec "$CONTAINER" awg show awg0 dump 2>/dev/null; }

# backend — "kernel" when awg0 is a kernel amneziawg link, else "amneziawg-go".
backend() {
	if docker exec "$CONTAINER" ip -d link show awg0 2>/dev/null | grep -qw amneziawg; then
		echo kernel
	else
		echo amneziawg-go
	fi
}

# human_bytes <n>
human_bytes() {
	awk -v b="$1" 'BEGIN { split("B KiB MiB GiB TiB", u); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ } printf (i == 1 ? "%d %s" : "%.1f %s"), b, u[i] }'
}

# peer_rows — one line per client: name ip handshake-epoch rx tx, joined from
# the peer files and the live dump (handshake 0 when the server has no record).
peer_rows() {
	local name pub dump hs rx tx
	local -A by_pub=()
	# A stopped container has no dump: every client then shows no handshake.
	dump="$(awg_dump | tail -n +2 || true)"
	while IFS=$'\t' read -r pub _ _ _ hs rx tx _; do
		[[ -n "$pub" ]] && by_pub[$pub]="$hs $rx $tx"
	done <<<"$dump"
	while IFS= read -r name; do
		pub="$(peer_pub "$name")"
		printf '%s %s %s\n' "$name" "$(peer_ip "$name")" "${by_pub[$pub]:-0 0 0}"
	done < <(peer_names)
}

cmd_list() {
	local now name ip hs rx tx seen state
	require_installed
	load_config
	now="${AWGVPN_NOW:-$(date +%s)}"
	color_init
	printf '%-24s %-15s %-16s %-10s %-10s %s\n' NAME ADDRESS HANDSHAKE RECEIVED SENT STATE
	while read -r name ip hs rx tx; do
		if ((hs == 0)); then
			seen=never state=""
		else
			seen="$((now - hs)) s ago"
			if ((now - hs <= 180)); then state="${C_OK}connected${C_RESET}"; else state=""; fi
		fi
		printf '%-24s %-15s %-16s %-10s %-10s %s\n' "$name" "$ip" "$seen" "$(human_bytes "$rx")" "$(human_bytes "$tx")" "$state"
	done < <(peer_rows)
}

cmd_status() {
	local now connected=0 total=0 hs
	require_installed
	load_config
	now="${AWGVPN_NOW:-$(date +%s)}"
	while read -r _ _ hs _ _; do
		total=$((total + 1))
		((hs > 0 && now - hs <= 180)) && connected=$((connected + 1))
	done < <(peer_rows)
	printf 'Container:  %s (health: %s)\n' "$(container_state)" "$(docker inspect -f '{{.State.Health.Status}}' "$CONTAINER" 2>/dev/null || echo none)"
	printf 'Backend:    %s\n' "$(backend)"
	printf 'Mode:       %s\n' "$MODE"
	printf 'Endpoint:   %s:%s/udp\n' "$VPN_ENDPOINT" "$VPN_PORT"
	printf 'Subnet:     %s (server %s), MTU %s\n' "$VPN_SUBNET" "$(server_ip)" "$VPN_MTU"
	[[ "$MODE" == internal ]] && printf 'Routes:     %s\n' "$VPN_ROUTES"
	printf 'DNS:        %s\n' "$VPN_DNS"
	printf 'Versions:   amneziawg-go %s, amneziawg-tools %s\n' "$AMNEZIAWG_GO_VERSION" "$AMNEZIAWG_TOOLS_VERSION"
	printf 'Clients:    %d, connected now %d\n' "$total" "$connected"
}

# cmd_rotate — new obfuscation parameters for the server and every profile.
# Every client stops working until it imports its rewritten profile. When the
# new server does not come up, the old parameters and profiles come back.
cmd_rotate() {
	local d bak key name
	require_installed
	load_config
	d="$(data_dir)"
	bak="$d/rotate.bak"
	rm -rf "$bak"
	mkdir -m 700 "$bak"
	cp -p "$(obfs_file)" "$bak/obfs.env"
	[[ -d "$(clients_dir)" ]] && cp -pr "$(clients_dir)" "$bak/clients"
	key="$(awg_tool genkey)"
	[[ -n "$key" ]] || die "awg genkey returned nothing"
	(
		umask 077
		obfs_generate "$VPN_MTU" "$key" >"$(obfs_file)"
	)
	if ! stack_apply --force; then
		cp -p "$bak/obfs.env" "$(obfs_file)"
		if [[ -d "$bak/clients" ]]; then
			rm -rf "$(clients_dir)"
			cp -pr "$bak/clients" "$(clients_dir)"
		fi
		die "The server did not come up with the new parameters — restored the previous ones"
	fi
	while IFS= read -r name; do
		profile_write "$name"
	done < <(peer_names)
	state_save
	# The backup holds the old profiles with their private keys.
	rm -rf "$bak"
	printf 'New obfuscation parameters. Every client must import its new profile from %s/\n' "$(clients_dir)"
}

# latest_tag <repo> — the newest tag of amnezia-vpn/<repo> on GitHub.
latest_tag() {
	curl -fsS --max-time 15 "https://api.github.com/repos/amnezia-vpn/$1/tags" 2>/dev/null |
		sed -n 's/^ *"name": *"\([^"]*\)".*/\1/p' | head -n1
}

cmd_upgrade() {
	local go="${1:-}" tools="${2:-}" env="$ROOT_DIR/vpn.env" old_go old_tools
	require_installed
	load_config
	if [[ -z "$go" ]]; then
		printf 'amneziawg-go     current %s, latest %s\n' "$AMNEZIAWG_GO_VERSION" "$(latest_tag amneziawg-go || true)"
		printf 'amneziawg-tools  current %s, latest %s\n' "$AMNEZIAWG_TOOLS_VERSION" "$(latest_tag amneziawg-tools || true)"
		printf 'Switch with: ./awgvpn upgrade <go-tag> <tools-tag>\n'
		return 0
	fi
	[[ "$go" =~ ^v[0-9][0-9A-Za-z._-]*$ && "$tools" =~ ^v[0-9][0-9A-Za-z._-]*$ ]] ||
		die "Usage: awgvpn upgrade <go-tag> <tools-tag> — each tag looks like v3.1.20261116"
	old_go="$AMNEZIAWG_GO_VERSION" old_tools="$AMNEZIAWG_TOOLS_VERSION"
	set_env_key AMNEZIAWG_GO_VERSION "$go" "$env"
	set_env_key AMNEZIAWG_TOOLS_VERSION "$tools" "$env"
	export AMNEZIAWG_GO_VERSION="$go" AMNEZIAWG_TOOLS_VERSION="$tools"
	if ! { image_ensure && stack_apply --force; }; then
		set_env_key AMNEZIAWG_GO_VERSION "$old_go" "$env"
		set_env_key AMNEZIAWG_TOOLS_VERSION "$old_tools" "$env"
		export AMNEZIAWG_GO_VERSION="$old_go" AMNEZIAWG_TOOLS_VERSION="$old_tools"
		stack_apply --force || true
		die "The new versions did not come up — back on $old_go / $old_tools"
	fi
	printf 'Running amneziawg-go %s, amneziawg-tools %s\n' "$go" "$tools"
}

# cmd_down — the container stops and is removed; nothing else changes. A bare
# `docker compose down` in this directory fails: compose reads .env, and the
# values live in vpn.env. The next `up` finds no container and starts it.
cmd_down() {
	require_installed
	compose down || die "docker compose down failed — see the output above"
	printf 'Stopped and removed the %s container; keys and profiles stay. Start it again: ./awgvpn up\n' "$CONTAINER"
}

# cmd_uninstall [--purge] — remove this container and the amneziawg images
# only; --purge also deletes keys, parameters and profiles.
cmd_uninstall() {
	local purge=0 img
	[[ "${1:-}" == --purge ]] && purge=1
	docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
	while IFS= read -r img; do
		[[ "$img" == local/amneziawg:* ]] && docker image rm "$img" >/dev/null 2>&1 || true
	done < <(docker image ls --format '{{.Repository}}:{{.Tag}}' local/amneziawg 2>/dev/null)
	printf 'Removed the %s container and its images\n' "$CONTAINER"
	if ((purge)); then
		rm -rf "$(data_dir)" "$(clients_dir)"
		printf 'Deleted %s and %s\n' "$(data_dir)" "$(clients_dir)"
	fi
}
