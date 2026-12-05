# MODE=internal — only private networks through the VPN

Russian version: [mode-internal.RU.md](mode-internal.RU.md). The other mode:
[mode-full.md](mode-full.md).

## What it does

Only the networks listed in `VPN_ROUTES` go through the tunnel. Everything
else — sites, messengers, video — goes straight from the device, as without
a VPN. The device reaches servers in a cloud VPC or an office network as if it
were inside that network, and its own internet stays as fast as it was.

Use this mode for access to private networks: databases, admin panels,
internal sites, SSH to machines without a public address. It does not get
around blocking of public sites: those go past the tunnel.

## What the server host needs

`awgvpn` does not build routes; it uses the ones the host already has.

1. **The host must reach every network in `VPN_ROUTES` itself.** A cloud VPC,
   a peering, a site-to-site VPN, a second network interface — whatever gives
   the host a route. Check it on the host:

   ```bash
   ip route get 10.0.1.25           # an address inside VPN_ROUTES
   ping -c 2 10.0.1.25
   ```

   No route from the host means no route for the devices.

2. **The internal machines see the host's address, not the device's.** The
   container and Docker replace the device's address with their own on the way
   out (`MASQUERADE`). Open the internal machines' security groups or
   firewalls to the host's private address. Their logs show that address for
   every device.

3. **A DNS server that knows the internal names**, reachable from the host:
   the VPC resolver or the office DNS.

## Settings in vpn.env

| Setting | Value | Checked by awgvpn |
|---|---|---|
| `MODE` | `internal` | — |
| `VPN_ROUTES` | the internal networks, comma-separated CIDRs: `10.0.0.0/16,192.168.10.0/24` | required; each one a network address (`10.0.0.0/16`, not `10.0.0.5/16`); `0.0.0.0/0` is refused — that is `MODE=full` |
| `VPN_DNS` | the internal DNS servers, comma-separated IPv4 addresses | required, IPv4 |

Two more rules:

- **`VPN_SUBNET` must not overlap `VPN_ROUTES`.** The devices' own addresses
  inside a route would break that route for them. Every command refuses such
  a `vpn.env` and names the route.
- **`VPN_DNS` should lie inside `VPN_ROUTES`.** The device sends DNS queries to
  `VPN_DNS`; an address outside `VPN_ROUTES` goes past the tunnel, and an
  internal DNS server is rarely reachable from outside. `doctor` warns and
  names each such server. A public resolver there is a valid choice when
  internal names are not needed, so this is a warning, not an error.

`./awgvpn suggest` prints the private networks in the host's routing table
and the host's DNS servers: a starting point for both settings.

## The profile

```ini
[Interface]
Address = 10.30.0.2/32
DNS = 10.0.0.2

[Peer]
AllowedIPs = 10.0.0.0/16, 192.168.10.0/24, 10.30.0.0/24
```

`AllowedIPs` is `VPN_ROUTES` plus `VPN_SUBNET`. The device sends only these
addresses into the tunnel. `VPN_SUBNET` is there so that the server's tunnel
address (`10.30.0.1`) is reachable too.

### DNS

The profile sets `VPN_DNS` as the device's DNS while the tunnel is on, for
every name: internal and public. So the internal DNS server answers public
names too. VPC resolvers and office DNS servers usually do. If yours does
not, the device cannot resolve public sites while the tunnel is on.

## How the traffic flows

1. The device sends a packet to `10.0.1.25`. The address is in
   `AllowedIPs`, so it goes into the tunnel, to `VPN_ENDPOINT:VPN_PORT`.
2. The container receives it on `awg0`, replaces the source address
   (`MASQUERADE`) and sends it to the host.
3. The host routes it to `10.0.1.25` by its own routing table.
4. `10.0.1.25` answers the host; the reply goes back through the tunnel.

A packet to a public site never enters the tunnel.

## Install

```bash
cp vpn.env.example vpn.env
./awgvpn suggest         # the host's private networks and DNS servers
vi vpn.env               # MODE=internal, VPN_ROUTES, VPN_DNS, USERS
./awgvpn install
./awgvpn doctor
```

## Switch an existing server to internal

1. In `vpn.env`, set `MODE=internal`, `VPN_ROUTES` and `VPN_DNS`.
2. Run `./awgvpn up`. It refuses an empty `VPN_ROUTES` or `VPN_DNS` and a
   `0.0.0.0/0` route before it changes anything.
3. `up` prints `./awgvpn add …` with every client. Run it and import the new
   profile on each device. Until then a device keeps sending all its traffic
   through the server.

The server serves one mode for every client. To give some devices full
access and others internal access, run two servers on two hosts.

## Check

On the server:

```bash
./awgvpn status          # Mode: internal, Routes: …
./awgvpn doctor          # ok mode: internal
```

On the device, with the tunnel on:

- an internal address answers: `ping 10.0.1.25`, or open the internal site;
- an internal name resolves: `nslookup db.internal`;
- a "what is my IP" page (`https://ifconfig.me`) shows the device's own
  address, not the server's: public traffic goes past the tunnel.

## When it does not work

| Symptom | Where to look |
|---|---|
| no handshake in `./awgvpn list` | the UDP port in the cloud firewall; same as in full mode |
| handshake, but internal addresses do not answer | `ip route get <address>` on the host; the internal machine's security group must allow the host |
| internal addresses answer, names do not resolve | `VPN_DNS` outside `VPN_ROUTES`, or the DNS server does not accept the host |
| public sites stop resolving with the tunnel on | the internal DNS server does not answer public names |
| a site on the local network of the device stops opening | `VPN_ROUTES` overlaps the device's own network (a home `192.168.1.0/24`, for example); narrow the route |
