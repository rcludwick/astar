---
icon: lucide/globe
---

# The public page

`astar-server` can serve a **public, read-only status page** showing active
links, current talker, daily activity, a live spectrum and level meter, and
optional **live net audio**. It runs on a dedicated listener separate from the
[control port](control-api.md) and exposes no controls that modify node state.

It is disabled until `[web] public_bind` is set in `node.toml`.

!!! info "Two listeners, two routers"

    The control port (`[control] bind`, loopback by default) serves all routes,
    including `POST /key`. The public listener runs a **separate** router with a
    closed allowlist of read-only `GET` routes. Every other path returns `404`
    regardless of HTTP method, so admin routes cannot be reached on the public
    port.

## Turning it on

The fastest setup uses [sslip.io](https://sslip.io), a public DNS service that
resolves `108-175-15-153.sslip.io` to `108.175.15.153` with no DNS account
required:

```toml
[web]
public_bind = "0.0.0.0:443"
public_hostnames = ["108-175-15-153.sslip.io"]   # your IP, dots as dashes
```

Open TCP ports **80 and 443** to the host. Port 80 answers Let's Encrypt HTTP-01
challenges and redirects other requests to HTTPS. Restart the node to obtain a
certificate; the page is then served at `https://108-175-15-153.sslip.io/`.

If you manage your own domain (for example at Porkbun), the node can also handle
DNS and DNS-01 challenges; see [Porkbun](#porkbun).

## Live audio

Setting `[stream] enabled = true` adds a play button to the page and serves two
live streams of the same audio:

| Stream | Format | Delay |
|---|---|---|
| Page player | Opus over WebSocket (`/stream.ws`), decoded in the browser | ~0.4 s |
| `/stream.mp3` | Standard MP3 stream for VLC, mobile audio players, or scanner apps | ~6 s |

```toml
[stream]
enabled = true
```

**Included audio:** the mixed audio received from all linked nodes and any
monitored M17 reflector. **Excluded audio:** node announcements, IDs, greetings
(played privately to members), and all audio in parrot or handset mode. In
parrot or handset mode, the page shows "No live audio in this mode" regardless
of `enabled`, and streaming resumes automatically when the node returns to
bridge or conference mode.

Continuous silence is streamed between transmissions so clients stay connected.
`max_listeners` caps both streams combined; excess clients receive "Full, try
again shortly". Stalled listeners are dropped after 30 seconds to free their
slot.

**Browser requirements.** The low-delay Opus player requires HTTPS and WebCodecs
(current Chrome, Edge, Firefox, and Safari). Without WebCodecs, the page falls
back to `/stream.mp3`; if the binary was built without MP3 support, it displays
"Live audio needs a newer browser". Audio never autoplays; playback requires a
click. Volume and mute state persist per browser.

`/stream.mp3` requires the `stream-mp3` build feature (included in the static
release). The Opus player is included in all builds.

## Hostnames and `{node}`

`public_hostnames` lists the hostnames the page accepts and the names covered by
its TLS certificate. Requests for any other hostname (including a bare IP
address) receive `421 Misdirected request` to prevent DNS rebinding. Requests
with no `Host` header receive `400 Bad Request`.

Entries may include `{node}`, which expands to `[register] node_id`. When
`[web.dns]` is configured, `public_hostnames` can be omitted and defaults to
`{node}.<domain>`:

| `node_id` | `[web.dns] domain` | `host` | Effective hostname |
|---|---|---|---|
| `69586` | `example.net` | *(default `{node}`)* | `69586.example.net` |
| `69586` | `example.net` | `"radio{node}"` | `radio69586.example.net` |
| `69586` | `example.net` | `""` | `example.net` |

Hostnames are matched case-insensitively, ignoring trailing dots and ports.
Using `{node}` without a `[register]` section causes a startup error naming
`[register]`. IP addresses and `*.` wildcards are also rejected because
certificates cannot be issued for them here.

## HTTPS

Certificates are obtained from **Let's Encrypt** via a built-in ACME client,
with no external Caddy, nginx, or certbot required.

- Certificates and the ACME account key are stored under `acme/` in the state
  directory with mode `0600`.
- Stored certificates are served immediately after restart.
- Renewal runs 30 days before expiration. If renewal fails, the existing
  certificate continues serving while retries back off from 1 minute to 1 hour.
- Issued certificates are never discarded. If saving to the state directory fails,
  the certificate is still served while only the save is retried. If loading
  fails, the node waits 6 hours before ordering another.
- Issuance is capped at **three certificates per week** for the same hostnames
  (within Let's Encrypt's limit of five), tracked in `acme/issued.json`. When
  the cap is reached, the admin status page shows when the next order is
  permitted.
- **Before the first certificate arrives**, the page is served over plain HTTP
  on both ports, with the pending status shown on the admin page. Browsers
  enable the low-delay Opus player only over HTTPS.
- HTTPS responses send `Strict-Transport-Security: max-age=31536000` for the
  configured hostnames only (no `includeSubDomains`), and never over plain HTTP.
- `acme_staging = true` uses Let's Encrypt's staging CA for testing (untrusted
  by browsers, with higher rate limits).

HTTPS requires a build with the `public-tls` feature (included in release
builds, or `cargo build -p astar-server --features public-tls`). Without it, the
public page runs over plain HTTP and logs a startup notice.

## DNS providers

`[web.dns]` integrates with your DNS provider for two tasks: **Dynamic DNS**
(keeping your page's A record pointed at this host's IPv4 address) and
**DNS-01** certificate validation (writing a temporary TXT record instead of
requiring port 80).

`provider` defaults to `"porkbun"`. Each provider uses an API credential created
in the provider's control panel:

| `provider` | Credential to create | Credential key | Environment variable | Build |
|---|---|---|---|---|
| `"porkbun"` (default) | API key and secret API key with DNS permission | `porkbun_pk`, `porkbun_sk` | `PORKBUN_API_KEY`, `PORKBUN_SECRET_API_KEY` | any build with `public-tls` |
| `"cloudflare"` | Cloudflare API token (Zone → DNS → Edit) | `dns:cloudflare` | `ASTAR_DNS_CLOUDFLARE_TOKEN` | release build only |
| `"digitalocean"` | DigitalOcean personal access token | `dns:digitalocean` | `ASTAR_DNS_DIGITALOCEAN_TOKEN` | release build only |
| `"desec"` | deSEC token | `dns:desec` | `ASTAR_DNS_DESEC_TOKEN` | release build only |
| `"hetzner"` | Hetzner DNS API token | `dns:hetzner` | `ASTAR_DNS_HETZNER_TOKEN` | release build only |
| `"linode"` | Linode personal access token | `dns:linode` | `ASTAR_DNS_LINODE_TOKEN` | release build only |
| `"gandi"` | Gandi personal access token | `dns:gandi` | `ASTAR_DNS_GANDI_TOKEN` | release build only |
| `"vultr"` | Vultr API key | `dns:vultr` | `ASTAR_DNS_VULTR_TOKEN` | release build only |
| `"ionos"` | IONOS API key (prefix.secret) | `dns:ionos` | `ASTAR_DNS_IONOS_TOKEN` | release build only |
| `"bunny"` | bunny.net API key | `dns:bunny` | `ASTAR_DNS_BUNNY_TOKEN` | release build only |
| `"gcore"` | Gcore API token | `dns:gcore` | `ASTAR_DNS_GCORE_TOKEN` | release build only |

Porkbun works in any build with `public-tls`. All other providers require the
`dns-providers` feature (included in release builds); builds without it fail at
startup with an error stating so.

### Porkbun

For domains registered at [Porkbun](https://porkbun.com), the node can update
dynamic DNS and complete DNS-01 validation.

#### 1. Turn on API access for the domain

In Porkbun's **Domain Management**, open your domain's details and enable **API
Access**. Without it, API calls fail with `API_ACCESS_DISABLED` and the node
logs a reminder to enable it.

#### 2. Create an API key

Create a key at [porkbun.com/account/api](https://porkbun.com/account/api).
Porkbun displays two values once:

- **API key**, starting with `pk1_`
- **secret API key**, starting with `sk1_`

Restrict the key to the **DNS** permission and this single domain when creating
it.

#### 3. Give the keys to the node

Store the keys in your configured `[secrets] source`, never in `[web]`:

| `[secrets] source` | Where to place the keys |
|---|---|
| `file` | `porkbun_pk` and `porkbun_sk` in `credentials.toml`, or **Public page → Porkbun API key** on the settings page |
| `env` | `PORKBUN_API_KEY` and `PORKBUN_SECRET_API_KEY` environment variables |
| `config` | `porkbun_pk = "pk1_…"` and `porkbun_sk = "sk1_…"` under `[secrets]` in `node.toml` (mode `0600`) |
| `control` | `POST /secrets` with usernames `porkbun_pk` and `porkbun_sk` |

Keys are read at startup and never appear in logs, error messages, the status
page, or the settings page (which shows presence only).

#### 4. Configure `[web.dns]`

```toml
[register]
node_id = "69586"

[web]
public_bind = "0.0.0.0:443"     # public_hostnames defaults to {node}.<domain>

[web.dns]
provider = "porkbun"
domain = "example.net"          # the zone registered at Porkbun
ddns = true                     # keep 69586.example.net pointed here
```

At startup, the node queries Porkbun for this host's public IPv4 address and
creates or updates the A record for `69586.example.net`. It rechecks every
`ddns_interval_secs` and writes only when the address changes, logging only the
hostname and IP address.

For TLS issuance, the node creates a TXT record at
`_acme-challenge.69586.example.net`, waits until Porkbun's nameservers serve it,
and then requests Let's Encrypt validation. The challenge TXT record is always
deleted afterward regardless of outcome; any unrelated TXT records at the same
name are left untouched.

### Cloudflare

Example configuration for [Cloudflare](https://www.cloudflare.com). Create an
API token with **Zone → DNS → Edit** permission for the zone, then configure
`[web.dns]`:

```toml
[web]
public_bind = "0.0.0.0:443"

[web.dns]
provider = "cloudflare"
domain = "example.net"
ddns = true
ip_source = "https://ip.example.org/"   # any https URL that answers with your public IPv4
```

Provide the token via one of three methods (never in `[web]`):

* Environment variable `ASTAR_DNS_CLOUDFLARE_TOKEN`
* `"dns:cloudflare" = "…"` in `credentials.toml`
* `POST /secrets` on the control port with username `dns:cloudflare`

All other non-Porkbun providers work identically using the credential key and
environment variable from the table above. These tokens have no settings-page
field and cannot be placed inline in `node.toml`. Their key names are never
accepted as inbound IAX2 usernames.

If a token is missing, the node logs it, reports both the credential key and
environment variable in status, and skips DNS operations. Provider API calls
time out after 60 seconds, and provider error messages are logged with the token
stripped.

### Where the public address comes from

Dynamic DNS requires this host's public IPv4 address, controlled by `ip_source`:

* Absent or `"provider"`: uses Porkbun's `/ping` endpoint (Porkbun only).
* An `https://` URL returning the plain-text IPv4 address (e.g.,
  `ip_source = "https://ip.example.org/"`). Plain `http://` URLs and redirects
  to `http://` are rejected so the DNS target cannot be forged in transit.

`ip_source` is not needed when `ddns = false`. Invalid values, or non-Porkbun
providers with `ddns = true` or `ip_source = "provider"` without an `https://`
URL, fail at startup.

### How long DNS-01 waits

After writing the challenge TXT record, the node waits for propagation before
notifying Let's Encrypt. For Porkbun, it queries Porkbun's authoritative
nameservers directly. For other providers, it waits until the provider API lists
the record plus an additional 60 seconds, so issuance takes slightly longer.

## Settings

| Key | Default | Meaning |
|---|---|---|
| `[web] public_bind` | *(absent: disabled)* | Address and port for the public page (e.g., `0.0.0.0:443`). |
| `[web] public_hostnames` | `["{node}.<domain>"]` with `[web.dns]`, else none | Accepted hostnames and certificate SANs. `{node}` expands to the node number. Required when `[web.dns]` is absent. |
| `[web] acme_email` | *(none)* | Optional email address for Let's Encrypt expiry notices. |
| `[web] acme_staging` | `false` | Use Let's Encrypt's staging CA. |
| `[web] acme_challenge` | `"dns-01"` with `[web.dns]`, else `"http-01"` | ACME domain validation method. |
| `[web] acme_http_bind` | `"0.0.0.0:80"` under HTTP-01; none under DNS-01 | Port-80 listener for HTTP-01 challenges and HTTPS redirects. Set explicitly under DNS-01 to keep HTTP-to-HTTPS redirects. |
| `[web.dns] provider` | `"porkbun"` | DNS provider (see [DNS providers](#dns-providers)). Providers other than `"porkbun"` require the release build. |
| `[web.dns] domain` | — | Zone registered at the provider. All configured hostnames must fall under this zone. |
| `[web.dns] host` | `"{node}"` | Subdomain for the default hostname. `""` uses the apex domain. |
| `[web.dns] ip_source` | `"provider"` | `"provider"` (Porkbun only) or an `https://` URL returning public IPv4. Required as a URL for non-Porkbun providers when `ddns = true`. |
| `[web.dns] ddns` | `false` | Maintain an A record for each hostname pointing to this host. |
| `[web.dns] ddns_interval_secs` | `300` | IP check interval in seconds (minimum 60). |
| `[web.dns] ttl` | `600` | Record TTL in seconds. Minimum is 600 for all providers (matching Porkbun's floor). |
| `[stream] enabled` | `false` | Enable live audio streams (inactive in parrot and handset modes). |
| `[stream] max_listeners` | `25` | Combined listener cap across both streams (1–200). |
| `[stream] mp3_kbps` | `32` | `/stream.mp3` bitrate: 8, 16, 24, 32, 40, 48, or 64. |
| `[stream] opus_kbps` | `24` | WebSocket player Opus bitrate (6–128). |

## The admin link

The page's **Admin** link opens `/admin`. On builds with sign-in (release
builds), this opens the sign-in flow and then the admin pages under `/admin/`
(see [Signing in](admin.md)). Sign-in requires HTTPS (except on `localhost`), so
the page notes this until a certificate is issued.

On builds without sign-in, or when `[web] admin_on_public = false`, `/admin`
displays instructions for reaching the control port over an SSH tunnel:

```bash
ssh -L 8730:127.0.0.1:8730 you@your-node
```

Then open <http://localhost:8730>.

## A private page

Setting `[web] anonymous_status = false` requires a signed-in **listener** or
admin to view the page, event feed, or audio streams. Invite listeners from
**Users & invites** with the *Listener* role. Unauthenticated requests redirect
to sign-in and back. Static scripts and stylesheets remain public and contain no
node data. On builds without sign-in, a private page returns `503` rather than
serving openly.

Active streams on a private page terminate within 5 seconds of session logout,
expiration, or user removal.

## What the page never shows

Public status is constructed from an explicit allowlist: node number, mode,
linked nodes and reflectors with direction and uptime, current talker, last 20
link and key events, daily totals (midnight-to-midnight UTC; keys under 0.5 s
count toward totals but are omitted from the event feed), listener count, and
whether the stream is live. It never exposes IP addresses, ports, credentials,
configuration, Discord details, or registration state.

## Connection limits

Because the public bind is internet-facing, fixed limits are enforced with no
configuration keys:

| Limit | Value | Behavior when exceeded |
|---|---|---|
| Request read timeout | 10 s (TLS handshake, request headers, and body combined) | Connection closed. |
| Total concurrent connections | 1024 on `public_bind`; 256 on port 80 | New connections closed immediately. |
| Concurrent connections per address | 16 per port | New connections from that address closed immediately. |
| Concurrent streams per address | 4 (audio streams and event feeds combined; enough for two tabs) | `429 Too many streams open from your address` |
| Total concurrent event feeds | 256 across all addresses | `503 Full, try again shortly` |

Per-address limits group by IPv4 address or IPv6 `/64`. Port 80 uses a separate
connection pool so public traffic cannot block Let's Encrypt HTTP-01 checks.
With the default `max_listeners` of 25 (or any value above 4), no single address
can exhaust all audio slots.

## Ports

| Port | When active | Purpose |
|---|---|---|
| `public_bind` (443) | `[web] public_bind` is set | Public page and streams (HTTPS once a certificate exists, plain HTTP beforehand). |
| `acme_http_bind` (80) | Under HTTP-01, or set explicitly | Let's Encrypt HTTP-01 validation and redirect to HTTPS (serves the page before a certificate exists). |

Binding ports below 1024 requires privilege. The
[systemd unit printed by the server](../build/server.md#deploying-it-one-executable-one-config)
grants `CAP_NET_BIND_SERVICE`; in a rootless container, set
`net.ipv4.ip_unprivileged_port_start=80` on the host instead.
