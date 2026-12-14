# DNS

**AdGuard Home** is the resolver for the VPN clients (and, once the router's
DHCP is switched, for the whole LAN). It does two jobs:

1. **Split-horizon rewrites:** `*.<subdomain>.duckdns.org → <server LAN IP>`.
   Inside the LAN/VPN the service names resolve to the server directly, so
   nothing needs to be published on the internet for them to work.
2. **Ad and tracker blocking** with conservative lists.

The admin panel binds to `127.0.0.1:3000` (SSH tunnel).

## Fallback

The rescue netbook runs `dnsmasq` as the **secondary DNS**: it forwards to
AdGuard first and falls back to public resolvers (`strict-order`). VPN
clients receive both servers. Caveat: the fallback does not carry the
rewrites, so in an emergency use IP addresses, not names.

## Why it is not yet the LAN's DNS

When AdGuard was handed to the whole LAN, some phones and a TV stick
sometimes refused the Wi-Fi. The checklist before trying again to do in home:

- `allowed_clients` in AdGuard **silently drops** queries from clients not
  listed — loopback, Tailscale and every Docker network must be there;
- allow-list captive-portal checks (`captive.apple.com`) and the TV's
  telemetry endpoints;
- start with conservative block lists;
- keep a short query log, or you are blind.

Never give a public resolver as secondary DNS in DHCP: clients pick either
at random and bypass the filtering.
