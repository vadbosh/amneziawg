# MODE=full — all traffic through the VPN

Russian version: [mode-full.RU.md](mode-full.RU.md). The other mode:
[mode-internal.md](mode-internal.md).

## What it does

Every packet a device sends goes through the tunnel: web, messengers, DNS,
IPv4 and IPv6. The server sends it on to the internet from its own public
address. Sites see the server's address, not the device's, and the local
network sees only UDP packets to one port.

Use this mode to get around blocking, or on networks you do not trust: public
Wi-Fi, a hotel, a mobile network that filters traffic.

It is the default: `vpn.env.example` sets `MODE=full`.

## Settings in vpn.env

| Setting | Value | If left empty |
|---|---|---|
| `MODE` | `full` | — |
| `VPN_DNS` | DNS servers for the devices, comma-separated IPv4 addresses | `1.1.1.1,8.8.8.8` |
| `VPN_ROUTES` | leave empty | `doctor` warns when it is set: full mode ignores it |

Everything else — `VPN_ENDPOINT`, `VPN_PORT`, `VPN_SUBNET`, `VPN_MTU`, `USERS`,
`DEVICES` — works the same in both modes; see `README.md`.

## The profile

`./awgvpn add alice/android` writes `clients/alice/android.conf`. The lines that
depend on the mode:

```ini
[Interface]
Address = 10.30.0.2/32
DNS = 1.1.1.1, 8.8.8.8

[Peer]
AllowedIPs = 0.0.0.0/0, ::/0
```

`AllowedIPs = 0.0.0.0/0, ::/0` sends every address into the tunnel.
`PersistentKeepalive = 25` keeps the tunnel open through home routers and
mobile NAT.

## How the traffic flows

1. The device sends an encrypted UDP packet to `VPN_ENDPOINT:VPN_PORT`.
2. Docker passes it to the `amneziawg` container, to the `awg0` interface.
3. The container replaces the device's address (`10.30.0.x`) with its own
   (`MASQUERADE`) and sends the packet out.
4. The host sends it to the internet from its public address.

Replies go back the same way.

### IPv6

The profile sends IPv6 into the tunnel as well (`::/0`), and the server drops
it: the server gives its clients no IPv6. Without `::/0`, a phone on a
network with IPv6 would reach IPv6 sites past the VPN, and those sites would
see its real address. The cost: a site reachable only over IPv6 does not open
through the VPN. Such sites are rare.

### DNS

The device asks the servers in `VPN_DNS`, through the tunnel. The local
network sees neither the queries nor the names. Pick servers that the
network of the server can reach and that you trust: by default Cloudflare
and Google.

## Install

```bash
cp vpn.env.example vpn.env
vi vpn.env               # MODE=full is already there; set USERS, and VPN_DNS if needed
./awgvpn install
./awgvpn doctor
```

Then give each device its profile: the QR code (`./awgvpn qr <user>/android`)
for a phone, the `.conf` file for a computer.

## Switch an existing server to full

1. In `vpn.env`, set `MODE=full` and clear `VPN_ROUTES`. Set `VPN_DNS`, or leave
   it empty for the default.
2. Run `./awgvpn up`. The server takes the change at once, without a restart.
3. `up` prints `./awgvpn add …` with every client: the routes and the DNS live
   in the profiles, not on the server. Run that command.
4. Import the new profile on each device. Until then a device keeps its old
   routes.

## Check

On the server:

```bash
./awgvpn status          # Mode: full
./awgvpn doctor          # ok mode: full
./awgvpn list            # "connected" next to the device
```

On the device, with the tunnel on, open a "what is my IP" page (for example
`https://ifconfig.me`). It must show the server's address.

## What to watch

- **Speed** depends on the server's CPU: `amneziawg-go` encrypts in user
  space. A small cloud instance with 1/8 of a core gave about 56 Mbit/s down;
  3 cores gave about 87 Mbit/s each way.
- **UDP only.** A network that blocks all UDP, or the server's address, blocks
  this VPN too.
- **The server's address is your address** for every site. A site that blocks
  the hosting provider's addresses blocks you as well.
