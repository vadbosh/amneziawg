# awgvpn — install and maintain an AmneziaWG server

`./awgvpn` installs an AmneziaWG server in Docker and then maintains it. It
adds and removes clients and writes their profiles and QR codes. When a
network learns to block the server, it changes the obfuscation parameters.
All settings live in one file, `vpn.env`.

AmneziaWG is WireGuard with obfuscation that deep packet inspection (DPI)
does not recognise. `awgvpn` uses AmneziaWG 3.1: every server gets its own
random parameters, message headers are encrypted, and packets get random
trailers.

The server can run on the same host as an OpenVPN server in Docker without
touching it. When one protocol is blocked, clients still have the other.

Russian version: [README.RU.md](README.RU.md).

## What it does not do

AmneziaWG works over UDP only. If a network blocks all UDP traffic, or blocks
the server's IP address, AmneziaWG does not help. That needs another protocol,
for example one that looks like TLS.

## Clients

A client needs AmneziaWG 3.1 support. The official WireGuard apps cannot
connect: they do not know the obfuscation parameters. The AmneziaVPN app was
not tested with AWG 3.1 profiles.

Tested: WG Tunnel 5.10.1 on Android and a Windows client. The Linux options
below were not tested.

### Users and devices

A WireGuard key works on one device at a time: two devices with the same
profile push each other off. So every user gets a separate client for each
device in `DEVICES` (`android,windows,linux` by default), with its own key,
address and profile:

```
clients/
  alice/
    android.conf   android.png
    windows.conf   windows.png
    linux.conf     linux.png
  bob/
    ...
```

```bash
./awgvpn add bob carol      # users bob and carol, every device of DEVICES
./awgvpn add bob/ipad       # one more device for bob
./awgvpn qr bob/android     # the QR code in the terminal
./awgvpn revoke bob/ipad    # one device
./awgvpn revoke bob         # every device of bob
```

A device added to `DEVICES` is issued to every user by the next `up`. A device
removed from `DEVICES`, or a user removed from `USERS`, keeps working until
you revoke it.

Clients made before devices existed (`clients/phone.conf`) keep working.
`doctor` lists them. To file one under a user without a new key, run
`./awgvpn mv phone alice/android` before you change `USERS`; the steps are in
`CHANGELOG.md`.

The `.png` next to each profile is its QR code. A profile holds the private
key of the device: give it to that user only, over a private channel.

### Android: WG Tunnel 5.10.1 or later

Install it from one of these sources:

| Source | Link |
|---|---|
| Google Play | https://play.google.com/store/apps/details?id=com.zaneschepke.wireguardautotunnel |
| WG Tunnel's own F-Droid repository | https://fdroid.wgtunnel.com |
| IzzyOnDroid | https://apt.izzysoft.de/fdroid/index/apk/com.zaneschepke.wireguardautotunnel |
| GitHub, APK file | https://github.com/wgtunnel/android/releases |

On GitHub, take `wgtunnel-standalone-v<version>-arm64.apk` for a modern phone,
`-armv7.apk` for an old 32-bit one. The `fdroid` files are builds for the
F-Droid repository.

To import a profile, tap `+` in WG Tunnel and scan the QR code, or import the
`.conf` file.

### Windows: two clients, either one

| Client | Version | Install |
|---|---|---|
| WG Tunnel | 2.6.0 or later | `winget install -e --id WGTunnel.WGTunnel`, or `wgtunnel-<version>-win-x64-nsis.exe` from https://github.com/wgtunnel/desktop/releases |
| AmneziaWG for Windows | 3.1.0 or later | `amneziawg-amd64-<version>.msi` from https://github.com/amnezia-vpn/amneziawg-windows-client/releases (`arm64` and `x86` builds are there too) |

WG Tunnel needs Windows 10 version 1803 or later. Uninstall WG Tunnel 1.x
before installing 2.x. In either client, import the `.conf` file.

### Linux with a desktop: WG Tunnel

WG Tunnel 2.6.0 or later supports AmneziaWG up to 3.1 on Linux, x86_64 and
ARM64. Packages are on https://github.com/wgtunnel/desktop/releases: `.deb`,
`.rpm`, `.pacman` and `.tar.gz`.

```bash
sudo apt install ./wgtunnel-2.6.0-linux-amd64.deb      # Debian, Ubuntu
sudo dnf copr enable zaneschepke/wgtunnel && sudo dnf install wgtunnel   # Fedora
yay -S wgtunnel-bin                                    # Arch (AUR)
```

The tunnel runs as a system service. The host firewall must be `nftables`, or
`iptables` with the nft backend. On Arch, start the service yourself after
the install.

### WG Tunnel does not connect: turn off "Amnezia for all tunnels"

On every platform, keep **Settings → Advanced → Amnezia for all tunnels**
off. When it is on, WG Tunnel uses its values instead of the ones in the
profile. An empty value there stays empty for every tunnel. The tunnel
then sends a plain WireGuard handshake, the server drops it, and the client
never connects. The server shows no new handshake for that device in
`./awgvpn list`. Encryption is the same either way: the setting changes only
the obfuscation. To check, start the tunnel and open **Live configuration**:
it must show `Jc`, `S1` and `HeaderProtectionKey` from the profile.

### Linux without a desktop: `awg-quick`

The command-line client is the AmneziaWG kernel module and `amneziawg-tools`
(`awg`, `awg-quick`). Both must be version 3.1 or later. Install them from the
Amnezia repositories, as the module's README describes:
https://github.com/amnezia-vpn/amneziawg-linux-kernel-module#installation

```bash
# Ubuntu
sudo add-apt-repository ppa:amnezia/ppa && sudo apt install amneziawg
# Fedora
sudo dnf copr enable amneziavpn/amneziawg && sudo dnf install amneziawg-dkms amneziawg-tools

awg --version    # must print v3.1 or later
```

Then bring the tunnel up from the profile:

```bash
sudo install -D -m 600 phone.conf /etc/amnezia/amneziawg/awg0.conf
sudo awg-quick up awg0
sudo awg show awg0      # "latest handshake" means it is connected
sudo awg-quick down awg0
```

`awg-quick` names the interface after the file. An interface name has at most
15 characters, so name the file `awg0.conf`, whatever the client is called.
The `DNS =` line of the profile needs `resolvconf`; without it,
`awg-quick up` fails. Install `openresolv`, or delete the `DNS =` line.

## Installation

You need a Linux host with root access. If Docker is missing, `./awgvpn
install` installs it. The image is built from source on the host. A build on
a host with 1 GB of memory was not tested.

```bash
cd awgvpn                                   # this repository
git archive HEAD | ssh root@<host> 'mkdir -p /opt/awgvpn && tar -x -C /opt/awgvpn'
ssh root@<host>
cd /opt/awgvpn
cp vpn.env.example vpn.env                  # optional: install creates it
vi vpn.env                                  # USERS, DEVICES; VPN_PORT if the firewall needs a fixed port
./awgvpn install
./awgvpn doctor
./awgvpn qr <user>/android                  # QR code for a phone
```

`install` fills what you left empty in `vpn.env`:

- `VPN_ENDPOINT` — the host's public IPv4 address;
- `VPN_PORT` — a random free UDP port from 20000–60000. It is never `51820`,
  the WireGuard default that scanners try first, and never the OpenVPN port;
- `VPN_SUBNET` — a subnet that overlaps neither the host routes nor the
  OpenVPN subnet.

Then open `VPN_PORT` as UDP in the cloud firewall (security group, security
list). The host firewall usually needs no rule: traffic to a Docker published
port goes through `FORWARD`, not `INPUT`. A host with its own firewall script
is different: set `VPN_PORT` to a port that script allows, before `install`.

You can run `install` again. It keeps the keys, the obfuscation parameters,
the port, the subnet and the profiles.

## Next to OpenVPN in Docker

An OpenVPN server may run in Docker on the same host, in a container whose
name starts with `openvpn`, for example one set up by
[ovpn-installer](https://github.com/vadbosh/ovpn-installer). Then `awgvpn`
keeps `VPN_SUBNET` and `VPN_PORT` clear of its client subnet and its
published port. The client subnet exists only inside that container.
`awgvpn` reads it from the container's `VPN_SUBNET` variable, or takes
`10.20.0.0/24` when the variable is not set.

`suggest`, `install` and `doctor` run this check. `awgvpn` never stops,
restarts or changes that container, its image or its files. `uninstall`
removes only the `amneziawg` container and the `local/amneziawg` images.

`awgvpn` does not detect another VPN outside Docker or in a container with
another name. For such a VPN, set `VPN_SUBNET` and `VPN_PORT` by hand.

## Commands

| Command | What it does |
|---|---|
| `./awgvpn install` | installs Docker, builds the image, creates the server keys and the obfuscation parameters, starts the container, adds every device of `DEVICES` for the users in `USERS` and `USERS_FILE` |
| `./awgvpn up` | applies `vpn.env`. Client changes apply at once, without a restart. A server change recreates the container; if it does not come up, the previous config comes back. After a `VPN_SUBNET` change, each client whose address is outside the new subnet gets a new one. When the profiles must change, `up` prints the `./awgvpn add …` command that rewrites them |
| `./awgvpn add <user>[/<device>]…` | adds a user (every device of `DEVICES`) or one device and writes `clients/<user>/<device>.conf` and `.png`. For an existing device, it rewrites the profile with the same keys. `--reissue` makes new keys: the old profile stops working at once. `--file <file>` reads user names one per line |
| `./awgvpn qr <user>/<device>` | prints the profile as a QR code in the terminal |
| `./awgvpn revoke <user>[/<device>]…` | removes one device, or every device of a user, with keys and profiles; they are cut off at once |
| `./awgvpn mv <old> <user>/<device>` | renames a client and keeps its key and address, so a profile already imported on the device keeps working. It also moves a client from before devices existed: `./awgvpn mv phone alice/android` |
| `./awgvpn list` | clients: address, last handshake, traffic. "connected" means a handshake in the last 180 seconds |
| `./awgvpn status` | container, backend, mode, endpoint, subnet, versions, connected clients |
| `./awgvpn doctor` | checks with an `ok`/`warn`/`fail` verdict and the command that fixes each problem |
| `./awgvpn suggest [--write]` | proposes `vpn.env` values for this host; `--write` fills only empty values |
| `./awgvpn rotate` | new obfuscation parameters for the server and every profile |
| `./awgvpn upgrade [<go-tag> <tools-tag>]` | without tags, shows the current and the newest versions; with tags, builds them and switches. If the new versions do not come up, the old ones come back |
| `./awgvpn down` | stops and removes the container. Keys, profiles and the image stay; `./awgvpn up` starts it again. Use it instead of a bare `docker compose down`, which fails here with `required variable VPN_PORT is missing a value`: compose reads `.env`, and the settings are in `vpn.env` |
| `./awgvpn uninstall [--purge]` | removes the container and the image; `--purge` also deletes `awg-data/` and `clients/` |

For details on a command: `./awgvpn <command> --help`.

## When to rotate

Use `./awgvpn rotate` when clients stop connecting and `doctor` finds nothing
wrong with the server: the network may have learned the current parameters.
After `rotate`, every client stops working until it imports its new profile.
There is no transition period: one server cannot accept two parameter sets.

## Profiles

The server sends nothing to the client when it connects. The routes, the DNS
servers, the address and the obfuscation parameters are all in the profile.
So after a change of `MODE`, `VPN_ENDPOINT`, `VPN_PORT`, `VPN_DNS`,
`VPN_ROUTES`, `VPN_SUBNET`, `VPN_MTU` or `AWG_I1`–`AWG_I5`, every client needs
a new profile. `up` prints the command for exactly the clients affected.

In `MODE=full` the profile sends IPv6 into the tunnel as well (`::/0`), where
it is dropped. Without that, a client's IPv6 traffic would go around the VPN.

## Modes

| | `MODE=full` | `MODE=internal` |
|---|---|---|
| `AllowedIPs` in the profile | `0.0.0.0/0, ::/0` | `VPN_ROUTES` and `VPN_SUBNET` |
| `VPN_ROUTES` | empty; `doctor` warns if it is set | required |
| `VPN_DNS` | defaults to `1.1.1.1,8.8.8.8` | required: the internal network's DNS |

Each mode in detail — what goes through the tunnel, what the host needs,
installing and switching, checks: [doc/mode-full.md](doc/mode-full.md),
[doc/mode-internal.md](doc/mode-internal.md).

## Speed

The server runs `amneziawg-go`, which encrypts in user space, so the speed
depends on the CPU. On an Oracle Cloud `VM.Standard.E2.1.Micro` (1/8 OCPU),
a speed test through the tunnel gave 56 Mbit/s down and 36 Mbit/s up. During
the test, the hypervisor took 40–60% of the CPU time away (`steal`). For more
speed, use a host with a full CPU core.

## What `doctor` checks

- Docker and Compose are installed, `vpn.env` passes validation, the client
  names are valid.
- The OpenVPN neighbour's subnet and port do not clash with `VPN_SUBNET` and
  `VPN_PORT`.
- The obfuscation parameters are within the AmneziaWG limits, and every
  profile carries the same shared values as the server.
- `awg-data/` and `clients/` are readable by root only.
- The container runs and is healthy, and `VPN_PORT` is published.
- `nat PREROUTING` has the `-j DOCKER` jump. A host firewall script may remove
  it; then clients lose their real address.
- At least one client had a handshake in the last 24 hours. If none had,
  check the port in the cloud firewall first.

The exit code is 1 when any check fails. The `hint:` lines after the checks
are commands to run as they are.

## Files

| Path | What it holds |
|---|---|
| `vpn.env` | the settings |
| `awg-data/server.key`, `server.pub` | the server key pair |
| `awg-data/obfs.env` | the obfuscation parameters, including `HeaderProtectionKey` |
| `awg-data/peers/<user>/` | the keys and address of each device |
| `awg-data/awg0.conf` | the server config, rendered from the files above |
| `clients/<user>/<device>.conf`, `.png` | the profile of one device and its QR code |

`awg-data/` and `clients/` hold private keys. Do not send profiles through
chats or e-mail; a profile is all someone needs to use the VPN. To cut off a
leaked profile, run `./awgvpn add --reissue <user>/<device>`.

## Development

```bash
tests/run.sh                                    # unit tests, no Docker needed
shellcheck -x awgvpn lib/*.sh container/*.sh tests/*.sh
bash tests/it_image.sh                          # builds the image, needs Docker
```
