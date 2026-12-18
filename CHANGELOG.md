# Changelog

## 0.2.1 — 2026-12-18

- `./awgvpn down` stops and removes the container and keeps keys, profiles
  and the image; `./awgvpn up` starts it again. A bare
  `docker compose down` fails in the install directory with
  `required variable VPN_PORT is missing a value`, because compose reads
  `.env` and the settings are in `vpn.env`.

## 0.2.0 — 2026-12-05

- Users and devices. Each user gets one client per device of the new
  `DEVICES` setting (`android,windows,linux` by default), each with its own
  key, address and profile in `clients/<user>/<device>.conf`. Commands take
  `<user>` (every device) or `<user>/<device>` (one); `STATIC_CLIENTS` takes
  `<user>/<device>=IPv4`.
- `./awgvpn mv <old> <user>/<device>` renames a client and keeps its key and
  address. Clients from 0.1.0 keep working; `doctor` names each one with the
  `mv` command that files it under a user.
- Breaking: a `STATIC_CLIENTS` entry must name a device. Change
  `phone=10.30.0.5` to `<user>/<device>=10.30.0.5` before any command runs.

Upgrade from 0.1.0, in this order, before any `up` or `install`:

1. Move each client under a user, keeping its key:
   `./awgvpn mv phone alice/android`.
2. In `vpn.env`, set `USERS` to the user names (`USERS=alice`) and
   `DEVICES`.
3. `./awgvpn up` issues the devices the users do not have yet.

Run `up` first and it issues every device of `DEVICES` for the old names
in `USERS` (`phone/android`, …) next to the old clients.

## 0.1.0 — 2026-12-04

First release.

- `./awgvpn` with `install`, `up`, `add`, `qr`, `revoke`, `list`, `status`,
  `doctor`, `suggest`, `rotate`, `upgrade`, `uninstall`.
- AmneziaWG 3.1 profiles with header protection and random trailers; random
  obfuscation parameters per server.
- `amneziawg-go` `v3.1.20261116` and `amneziawg-tools` `v3.1.20260812`, built
  from source on `debian:13-slim`.
- Runs next to an OpenVPN container named `openvpn*` without clashing with
  its subnet or port.
- Tested with WG Tunnel on Android and a Windows client on Oracle Cloud
  `VM.Standard.E2.1.Micro`.
