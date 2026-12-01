---
icon: lucide/globe
---

# EchoLink

EchoLink connects licensed amateur radio operators over the internet. Each
station (computer client, radio link, or conference server) has a callsign and a
**node number**, and active stations are listed in EchoLink's **directory**.

`astar-server` can sign in to that directory as a node and dial EchoLink
stations into its conference alongside AllStar links and handsets:

* The EchoLink station **hears the conference** (mix-minus, excluding its own
  audio).
* The conference **hears the EchoLink station**, mixed in for all other members.

Multiple EchoLink stations can be connected simultaneously. Calls are outbound
only: the node dials stations, and inbound EchoLink calls are ignored.

EchoLink support is compiled into every `astar-server` binary but remains
inactive unless `node.toml` contains an `[echolink]` section.

## Before you start: a `-L` or `-R` callsign

EchoLink requires a suffixed callsign for nodes: **`-L`** for a simplex link
or **`-R`** for a repeater. EchoLink treats each suffixed callsign as a separate
account that must be registered and validated independently, even if your base
callsign is already validated. Register it by signing in once with official
EchoLink software using the `-L` or `-R` callsign, then complete validation on
EchoLink's [validation page](https://www.echolink.org/validation/). See the
[macOS app EchoLink guide](../macos/echolink.md#before-you-start-register-and-validate-your-callsign)
for step-by-step instructions. `astar` does not perform registration or
validation.

EchoLink transmits passwords unencrypted, so use a unique password for the
node's callsign.

## The `[echolink]` section

```toml
[echolink]
callsign = "KX7ABC-L"
servers  = ["servers.echolink.org", "naeast.echolink.org",
            "nasouth.echolink.org", "backup.echolink.org"]
location = "Anytown, ST"
```

| Key | Default | Meaning |
|---|---|---|
| `callsign` | required | Node's EchoLink callsign. Must end in `-L` or `-R`; uppercased on load. Missing suffixes fail startup with `echolink.callsign: "KX7ABC" has no -L or -R suffix; EchoLink requires one for a node`. |
| `servers` | the four above | Directory servers tried in order, backing off up to 10 minutes on failure. An empty list fails startup with `echolink.servers: at least one server is needed`. |
| `location` | `""` | Short description displayed beside your callsign in the directory (e.g., city/state). |

Unknown keys in `[echolink]` cause a startup error. `deploy/node.toml.example`
contains a commented-out template for this section.

## The password

The password is a **secret**: it never goes in `node.toml` and never appears on
the settings page. It is stored under the key `echolink:<CALL>`, where `<CALL>`
is the configured callsign (for example `echolink:KX7ABC-L`). Provide it in one
of three ways:

* **Environment variable:** set `ASTAR_ECHOLINK_PASSWORD` before startup (works
  under any `[secrets] source`).
* **Credentials file:** add a line to `credentials.toml`:

    ```toml
    "echolink:KX7ABC-L" = "…"
    ```

* **Control port** at runtime:

    ```bash
    curl -X POST http://127.0.0.1:8730/secrets \
         -d '{"username":"echolink:KX7ABC-L","secret":"<password>"}'
    ```

The node logs in to the directory at startup when both `[echolink]` and the
password are present. Without a password, it does not log in and the EchoLink
card on the admin page displays *no password: set the echolink:KX7ABC-L secret*.
Setting the secret via `POST /secrets` triggers login immediately without a
restart. Updating the password while already logged in takes effect at the next
restart.

Logging in lists the node in the EchoLink directory; it does not dial any
station automatically.

## Calling a station

Admins dial stations from the **EchoLink card** on `/admin/` by node number or
callsign. The card shows login state, connected stations, and a **Disconnect**
button for each (see [Signing in](admin.md#the-echolink-card)). Scripts can dial
via [`POST /echolink`](control-api.md#post-echolink).

Dials only accept stations present in the EchoLink directory. Requests cannot
specify raw IP addresses; addresses come exclusively from the directory.

While at least one EchoLink station is connected:

* **`POST /key` is refused** with *refusing to key: an EchoLink session is
  active and EchoLink transmit is not remotely keyable*. The node's radio cannot
  be keyed from the control port while EchoLink stations are connected.
* **Settings-page restarts are refused** unless confirmed, counting connected
  EchoLink stations alongside active AllStar links (e.g., "1 EchoLink station").

**10-minute continuous-audio cutoff.** If conference audio plays continuously to
an EchoLink station for 10 minutes without a pause, the node stops sending audio
to that station until the net pauses. The station's row on the EchoLink card
shows a **stopped at 10 min** pill, and the log records *Stopped sending the net
to … after 10 minutes of continuous talk*. This limit cannot be disabled.

If a dialed station is not in the cached station list (which may be up to 10
minutes old), the dial returns *Not in the station list yet — refreshing…* and
requests a fresh list from the directory so you can retry shortly. Directory
refreshes are rate-limited to once every 30 seconds.

Passwords containing line breaks or non-ASCII characters (such as `¬`) are
rejected before transmission and reported on the card; replace the secret with a
plain ASCII password.

The bridge must be in conference mode (`[bridge] mode = "bridge"` or
`"conference"`). Dials in `"handset"` or `"parrot"` mode are refused.

On shutdown, the node hangs up all EchoLink stations and then logs out of the
directory last, with a 10-second timeout so a slow directory does not delay
AllStar disconnects.

## Ports

EchoLink uses three fixed ports:

| Port | Direction | Purpose |
|---|---|---|
| TCP 5200 | outbound | Directory login, station list, and logout. |
| UDP 5198 | outbound + replies | Voice audio. |
| UDP 5199 | outbound + replies | Call control (participant list, keepalives, chat). |

Because calls are outbound only, no inbound port forwarding is required. A
stateful firewall allowing these outbound connections and their replies is
sufficient.

**One login per public IP address.** EchoLink permits only one signed-in station
per public IPv4 address. Do not run another EchoLink client (such as a phone app
or a second node) behind the same public IP while this node is logged in.

## Why EchoLink can't run beside Discord or the public listener

EchoLink's [access policy](https://secure.echolink.org/access_policies.htm)
prohibits linking EchoLink to VoIP systems accessible directly from a computer.
The [Discord bridge](discord.md), the [public listener page](listening.md), and
`/stream.mp3` allow direct computer/browser access by unlicensed users.

Therefore, `astar-server` refuses to load `[echolink]` alongside them:

* With `[discord]`: *echolink: can't run with [discord] — EchoLink's access
  policy forbids linking it to VoIP systems people reach directly from a
  computer; remove one of the two sections*
* With `[web] public_bind` or `[stream] enabled = true`: *echolink: can't run
  with the public listener ([web] public_bind or [stream] enabled) — EchoLink's
  access policy forbids linking it to VoIP systems people reach directly from a
  computer; remove one of them*

The settings page enforces the same check on save and rejects conflicting
changes with the same error message.

## What it does not do yet

* **No incoming calls.** Inbound calls are ignored, and audio from stations this
  node did not dial is dropped silently.
* **No EchoLink Proxy.** Nodes behind carrier-grade NAT (shared public IPv4) may
  not receive EchoLink audio.
* **No restart memory.** Connected stations are not redialed after a restart;
  only the directory login resumes if the password is set.
