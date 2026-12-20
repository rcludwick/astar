---
icon: lucide/terminal
---

# Control API

`astar-server serve` exposes an HTTP control API and a Server-Sent Events stream on `[control] bind`.

!!! danger "Bind it to loopback, and never put a reverse proxy in front of it"

    This API can **key a transmitter**. `127.0.0.1:8730` is the standard bind address used in all examples below. By default, requests from loopback are trusted as the built-in **console** admin without sign-in, which allows local `curl` commands to work. Because trust is based on peer IP address, placing a reverse proxy on the host would expose admin access externally; requests carrying `Forwarded` or `X-Forwarded-For` are rejected from loopback trust, but you should not rely on that safeguard. For remote admin access, sign in on the public page ([Signing in](admin.md)) or use an SSH tunnel. When built with `auth`, non-loopback peers must sign in, and `[control] loopback_login = true` requires sign-in on loopback as well.

## Conventions

* Commands use `POST` with JSON bodies; parameterless commands accept an empty body.
* State-returning commands respond with the **snapshot** JSON described below. Other commands respond with `{"ok":true}`.
* Errors return `{"error":"<message>"}` with status `400` (invalid request body) or `500` (command failed). Error messages never include secrets.
* **Every request must send a valid `Host` header** matching `localhost`, a loopback literal, or the configured `[control] bind` address. Any other `Host` returns `403 {"error":"cross-origin requests are not accepted on this port"}` on all routes, including `/events`. A missing `Host` header returns `400 Host required`. `curl` sets `Host` automatically; this check blocks DNS-rebinding attacks from browsers.
* **Request bodies are limited to 64 KiB.** Larger bodies are rejected before parsing with `413 {"error":"request body exceeds 65536 bytes"}`.
* **Every `POST` enforces Origin and Content-Type rules.** If an `Origin` header is present, it must match `Host` (`Origin: null` never matches), or the server returns the `403` error above. Browser requests (carrying `Origin` or `Sec-Fetch-Site`) must send `Content-Type: application/json`, or the server returns `415 {"error":"<METHOD> <path> requires Content-Type: application/json"}`, preventing cross-site `<form>` submissions from keying the transmitter. Because `curl` sends neither header, the `curl` examples below work with or without `-H 'Content-Type: application/json'`.
* The settings routes, `POST /discord/admin`, `POST /m17`, and `POST /echolink` always require `Content-Type: application/json` from all clients, including `curl`.

## Connections

The control port serves one request per TCP connection and closes it (`Connection: close`). Request bodies must include `Content-Length`; chunked transfer encoding is rejected before reading with `411 {"error":"chunked request bodies are not accepted; send Content-Length"}` (`curl -d` and `--data-binary` send `Content-Length`). `GET /events` streams without chunked framing until either side closes the connection. Local clients connecting from loopback share a limit of 128 concurrent connections, of which up to 64 may be event streams. Every response includes `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, and the Content Security Policy header.

## The `/admin/` prefix

Every route below is also exposed under `/admin/` (`/admin/status`, `/admin/key`, `/admin/settings`, etc.) on both the control port and (for signed-in admins) the public listener. Admin web pages use relative URLs so they work under either prefix. `/admin` redirects to `/admin/`. Unprefixed routes remain available on the control port for `curl` and scripts; on the public listener they return `404`.

## Sign-in routes

When built with `auth`, `/auth/*` provides the authentication API (sessions, passkey/security-key ceremonies, TOTP codes, invites, users, and activity log) used by the pages in [Signing in](admin.md). Every `POST` under `/auth/*` requires `Content-Type: application/json` and a matching `Origin` when present. Errors use `{"error":"<code>","message":"<sentence>"}`, such as `signin_required` (401), `reauth_required` (401: step-up confirmation required), and `admins_only` (403). `POST /auth/cli/invite` and `POST /auth/cli/revoke-sessions` are restricted to loopback peers on the control port (used by `astar-server admin` to talk to a running node) and return `404` elsewhere.

## Status

### `GET /status`

Returns a point-in-time JSON snapshot:

```json
{
  "node_id": "77777",
  "listening": true,
  "registered": true,
  "calls": [],
  "links": []
}
```

| Field | Meaning |
|---|---|
| `node_id` | This node's ID (the registration username), or `null` if registration is not configured. |
| `listening` | Whether the inbound listener is accepting calls. |
| `registered` | Whether registration with the upstream registrar is active. |
| `calls` | Active calls. |
| `links` | Active node-to-node links (analogous to `app_rpt` `RPT_LINKS`). |
| `m17` | Active M17 monitor state; omitted when no monitor is running (see `POST /m17`). Never listed in `links`. |
| `m17_enabled` | `true` when `node.toml` has an `[m17]` section with `enabled = true`. |
| `m17_relay` | Present only when `m17_enabled` is `true`: contains `relays_to` (`allstar`, `echolink`) indicating current relay targets, and `warning` (the text displayed on the admin and settings pages). Uses the same counts as the `POST /m17` response. |
| `m17_available` | `true` when a Codec 2 decoder is available. The status page shows an **M17: no codec** badge when `m17_enabled` is `true` and this is `false`. |
| `echolink` | EchoLink leg state; present only when `node.toml` has an `[echolink]` section (see `POST /echolink`). |
| `echolink_enabled` | `true` when `node.toml` has an `[echolink]` section. |

The snapshot never contains passwords or tokens.

### `GET /` — status page

Serves the read-only status web UI (`/`, `/app.js`, and `/style.css`), which subscribes to `/events` to display live node state. It issues no control commands.

### `GET /events` — Server-Sent Events

Streams live JSON state updates, each with an `event` discriminator:

| `event` | Payload | Trigger |
|---|---|---|
| `snapshot` | full status snapshot | state changed |
| `incoming_call` | `from` | inbound call arrived |
| `registered` | — | registration succeeded |
| `register_failed` | `reason` | registration failed |
| `hangup` | `reason` | call ended |
| `link` | `kind` (`connected` / `disconnected` / `keyed`), `node`, `call`, optional `reason`, optional `keyed` | link lifecycle transition |
| `m17` | `kind` (`linking` / `connected` / `disconnected`), `reflector`, `module`, optional `reason` | M17 monitor transition (`reason` is included on `disconnected`) |
| `dtmf` | `call`, `digit`, optional `command` | DTMF digit received (`command` is set when completing a `*` sequence) |
| `announcement_started` / `announcement_finished` | `kind` (`id` / `event` / `join` / `link_connect` / `link_disconnect` / `m17_connect` / `m17_disconnect`) | announcement started or finished |

Events never contain secrets.

```bash
curl -N http://127.0.0.1:8730/events
```

## Calls

| Endpoint | Body | Effect |
|---|---|---|
| `POST /dial` | `{"node":"55553"}` | Place an outbound call. |
| `POST /hangup` | — | End the current call. |
| `POST /answer` | — | Answer a ringing inbound call (`answer = "manual"`). |
| `POST /reject` | — | Reject a ringing inbound call. |

```bash
curl -X POST http://127.0.0.1:8730/dial -d '{"node":"55553"}'
curl -X POST http://127.0.0.1:8730/hangup
```

## PTT

| Endpoint | Body | Effect |
|---|---|---|
| `POST /key` | — | Key the transmitter. |
| `POST /unkey` | — | Unkey. |

!!! danger "Remote keying, and one hard refusal"

    `POST /key` transmits. Treat it strictly as a manual operator action; never connect it to a timer, watchdog, or automated test.

    **The daemon refuses to key while a D-Star session is active.** The request fails with:

    ```
    refusing to key: a D-Star session is active and
    D-Star transmit is not remotely keyable
    ```

    D-Star is never remotely keyable. IAX2 and the console's own M17 client session are remotely keyable; the node's M17 *monitor* has no transmit path and cannot be keyed via `POST /key` (with only a monitor active, `POST /key` fails with `no active call`). This restriction is enforced by policy and must not be bypassed.

    **Keying is also refused while any EchoLink station is connected** (see [`POST /echolink`](#post-echolink)):

    ```
    refusing to key: an EchoLink session is active and
    EchoLink transmit is not remotely keyable
    ```

## Inbound listener

| Endpoint | Effect |
|---|---|
| `POST /enable_inbound` | Start accepting inbound calls. |
| `POST /disable_inbound` | Stop accepting inbound calls. |

## Registration

| Endpoint | Effect |
|---|---|
| `POST /register` | Register with the configured registrar. |
| `POST /deregister` | Deregister. |

## Node-to-node links

### `POST /link`

```json
{ "action": "connect", "node": "55553" }
```

| `action` | `app_rpt` equivalent | Meaning |
|---|---|---|
| `connect` | `*3<node>` | Full two-way link (transceive). |
| `monitor` | `*2<node>` | Receive-only link. |
| `disconnect` | `*1<node>` | Tear the link down. |

An optional `addr` field may specify a direct address instead of resolving the node number, restricted to loopback `ip:port` literals (`127.0.0.0/8` or `[::1]`) for local test rigs. Because dialing answers authentication challenges with the stored link secret, dialing arbitrary hosts would expose challenge responses to offline cracking. Any other `addr` (including hostnames) is rejected without dialing with `400 {"error":"addr: only a loopback ip:port literal (127.0.0.0/8 or [::1]) may be dialled directly; leave addr out to dial through AllStar"}`. Unknown actions return `400`.

## M17 reflector monitor

### `POST /m17`

Connects the node to an M17 reflector module as a **receive-only monitor**, or disconnects an active monitor. Reflector audio is mixed into the conference; the only packets sent to the reflector are connect, keepalive replies, and disconnect. Requires an `[m17]` section in `node.toml` (see [Configuration](configuration.md)).

!!! warning "The reflector's audio is relayed, and linked radios transmit it"

    Receive-only means the node never transmits voice back to the reflector. However, received reflector audio is mixed into the conference and relayed to all linked AllStar nodes and connected EchoLink stations, and any linked radio will transmit it on the air. Monitor only reflectors whose traffic you are authorized to rebroadcast under your license rules. The `monitor` response reports active relay counts (see below).

```json
{ "action": "monitor", "reflector": "M17-USA", "module": "C", "callsign": "AJ7HR" }
```

| `action` | Meaning |
|---|---|
| `monitor` | Connect as a receive-only monitor. Requires `reflector`, `module`, and `callsign`. |
| `disconnect` | Send disconnect to the reflector and stop the monitor. Other fields are ignored. |

* **No address field:** `reflector` is resolved by name from `[m17.reflectors]` and then from `[m17]` `directory`. Requests containing `addr` or any unknown field return `400`.
* **`callsign` is required and has no default in `node.toml`** so a call cannot inadvertently present an operator's callsign to a third-party reflector. Callsigns must be 1 to 9 characters (`A-Z`, `0-9`, `-`, `/`, `.`). `callsign`, `reflector`, and `module` are converted to uppercase.
* **One monitor at a time:** Runs alongside AllStar links and reports state via the `m17` field in `GET /status` and `m17` SSE events.
* An accepted `monitor` request returns `{"ok":true}` plus `relays_to` (current count of members that will receive reflector audio) and `warning` (human-readable relay notice). `allstar` counts inbound IAX2 legs and outbound transceive links (monitor-only links do not receive the mix and are excluded). `echolink` counts connected EchoLink stations.
* `{"ok":true}` indicates that linking has **started**, not that the reflector has accepted it. Watch for the `connected` event or `m17.state == "linked"`.
* There is no automatic reconnect, and restarting the node ends the monitor. Received audio does not yet use a jitter or reorder buffer.

```bash
curl -X POST http://127.0.0.1:8730/m17 \
     -H 'Content-Type: application/json' \
     -d '{"action":"monitor","reflector":"M17-USA","module":"C","callsign":"AJ7HR"}'
curl -X POST http://127.0.0.1:8730/m17 \
     -H 'Content-Type: application/json' \
     -d '{"action":"disconnect"}'
```

| Case | Status | Body |
|---|---|---|
| Missing `Content-Type: application/json` | `415` | `{"error":"POST /m17 requires Content-Type: application/json"}` |
| `Origin` does not match `Host` | `403` | `{"error":"cross-origin requests are not accepted on this port"}` |
| Invalid JSON, unknown `action`, or unknown field (e.g. `addr`) | `400` | `{"error":"bad request: …"}` |
| `monitor` missing `reflector`, `module`, or `callsign` | `400` | `{"error":"bad request: monitor needs reflector, module and callsign"}` |
| `module` is not a single character | `400` | `{"error":"bad request: module is one letter, A to Z"}` |
| `disconnect` with no active monitor | `500` | `{"error":"No M17 link is up."}` |
| Dial refused by node | `500` | `{"error":"<one sentence>"}` (see table below) |
| `monitor` accepted | `200` | `{"ok":true,"relays_to":{"allstar":3,"echolink":1},"warning":"The node never sends voice to an M17 reflector, … Right now that is 3 AllStar connections and 1 EchoLink station, and any of them with a radio will transmit what this reflector carries."}` |
| `disconnect` accepted | `200` | `{"ok":true}` |

Refusal conditions, evaluated in order:

| Condition | `error` |
|---|---|
| No `[m17]` section, or `enabled = false` | ``M17 isn't enabled on this node — its operator can add an `[m17]` section.`` |
| Invalid reflector name | ``A reflector name is letters, digits and '-' only.`` or ``A reflector name is 3 to 8 characters.`` |
| Invalid module | ``A module is a single letter, A to Z.`` |
| Invalid callsign | ``"AJ7 HR" isn't an M17 callsign — use 1 to 9 letters, digits, '-', '/' or '.'.`` |
| Unknown reflector | ``I don't know a reflector called M17-XYZ. The node's operator can add it under `[m17.reflectors]`.`` |
| Module not listed in directory | ``M17-ABC has modules A–D.`` (``has module A.`` for a single module) |
| No Codec 2 decoder | ``this node has no Codec 2 decoder — its operator chose the Codec 2 reference ([vocoder] m17 = "codec2"), which needs libcodec2 installed or astar-server built with codec2-static; m17 = "astar" needs neither.`` |
| Monitor already active | ``Already listening to M17 M17-USA C. `/hangup` first.`` |
| Bridge in handset or parrot mode | ``m17 error: no conference: bridge topology is handset/parrot`` |

Unknown reflectors are rejected before any socket is opened.

### Status and events

`GET /status` includes monitor state under `m17` (other fields omitted):

```json
{
  "m17": {"reflector":"M17-USA","module":"C","target":"M17-USA C","callsign":"AJ7HR","state":"linked","receiving":false,"talker":"KC1ABC","talker_secs_ago":3,"up_secs":125,"dropped_packets":0,"directory_generated":"2026-09-15"},
  "m17_enabled": true,
  "m17_available": true,
  "m17_relay": {"relays_to":{"allstar":3,"echolink":1},"warning":"The node never sends voice to an M17 reflector, …"}
}
```

| Field | Meaning |
|---|---|
| `reflector`, `module`, `target` | Linked reflector and module (`target` combines both). |
| `callsign` | Callsign presented to the reflector. |
| `state` | `linking`, `linked`, or `failed`. |
| `receiving` | `true` if a voice packet arrived within the last 400 ms. |
| `talker`, `talker_secs_ago` | Last station heard. Value comes unverified from the reflector; render as plain text. |
| `up_secs` | Seconds since the reflector accepted the link (`null` while linking). |
| `dropped_packets` | Voice packets dropped due to overlapping streams or faster-than-real-time arrival. |
| `directory_generated` | Date of the active reflector directory (`null` if none). |

On `GET /events`, each `m17` transition is followed by a `snapshot`:

```json
{"event":"m17","kind":"linking","reflector":"M17-USA","module":"C"}
{"event":"m17","kind":"connected","reflector":"M17-USA","module":"C"}
{"event":"m17","kind":"disconnected","reflector":"M17-USA","module":"C","reason":"reflector refused the link"}
```

Possible `reason` values: `reflector refused the link`, `reflector sent DISC`, `no reply for 30 s`, `could not resolve <host>: <error>`, `no Codec 2 decoder`, `conference gone`, `monitor stopped`, `hung up` (on `disconnect`), or `node shutting down`.

## EchoLink stations

### `POST /echolink`

Dials an EchoLink station into the conference or disconnects one. Connected stations participate as full mix-minus conference members. Requires an `[echolink]` section in `node.toml` and an active EchoLink directory login (see [EchoLink](echolink.md)).

```json
{ "action": "dial", "target": "9999" }
{ "action": "disconnect", "target": "W1AW" }
```

| `action` | Meaning |
|---|---|
| `dial` | Call the station identified by `target`: a node number (`9999`) or callsign (`*ECHOTEST*`, case-insensitive). |
| `disconnect` | Disconnect the station with callsign `target`. Omit `target` to disconnect all EchoLink stations. Directory login remains active. |

* **Admin-only:** Accessible to the console and signed-in admins; listeners are refused.
* **Strict JSON and Origin check (`same_origin_json`):** Requires `Content-Type: application/json` from all callers (including `curl`) and a matching `Origin` when present.
* **No address field:** Stations are resolved by node number or callsign from the directory list only. Requests containing `addr`, `host`, or any unknown field return `400`.
* `target` is trimmed and must be 1 to 32 non-whitespace characters.
* `{"ok":true}` indicates that dialing has **started**, not that the remote station has answered. Monitor `echolink.peers` in `GET /status` or `snapshot` events for `state == "connected"`.
* Multiple stations may be connected simultaneously. While any EchoLink station is connected, `POST /key` is refused (see [PTT](#ptt)).

```bash
curl -X POST http://127.0.0.1:8730/echolink \
     -H 'Content-Type: application/json' \
     -d '{"action":"dial","target":"9999"}'
curl -X POST http://127.0.0.1:8730/echolink \
     -H 'Content-Type: application/json' \
     -d '{"action":"disconnect","target":"*ECHOTEST*"}'
```

| Case | Status | Body |
|---|---|---|
| Missing `Content-Type: application/json` | `415` | `{"error":"POST /echolink requires Content-Type: application/json"}` |
| `Origin` does not match `Host` | `403` | `{"error":"cross-origin requests are not accepted on this port"}` |
| Invalid JSON, unknown `action`, or unknown field (e.g. `addr`) | `400` | `{"error":"bad request: …"}` |
| Refused by node | `500` | `{"error":"<one sentence>"}` (see tables below) |
| Success | `200` | `{"ok":true}` |

Dial refusals, evaluated in order:

| Condition | `error` |
|---|---|
| No `[echolink]` section | ``EchoLink isn't enabled on this node — its operator can add an [echolink] section.`` |
| Missing or invalid `target` | ``A dial needs a node number or callsign.`` |
| Not logged in | ``EchoLink isn't logged in yet: <reason>`` (for example, ``no password: set the echolink:KX7ABC-L secret``, ``still logging in``, or the directory error) |
| Target not in cached station list (triggers a directory refresh so a newly logged-in station appears on retry) | ``Not in the station list yet — refreshing…`` |
| Station already connected | ``EchoLink station 9999 is already connected to this node.`` |
| Bridge in handset or parrot mode | ``echolink error: no conference: bridge topology is handset/parrot`` |

Disconnect refusals:

| Condition | `error` |
|---|---|
| No `[echolink]` section | ``EchoLink isn't enabled on this node — its operator can add an [echolink] section.`` |
| Present but blank or invalid `target` | ``A disconnect needs a callsign; leave the target out to hang up on everyone.`` |
| Specified station not connected | ``No EchoLink station W1AW is connected to this node.`` |
| `target` omitted and no stations connected | ``No EchoLink station is connected to this node.`` |

A blank `target` is rejected rather than treated as "disconnect all" so an empty form submission cannot drop all stations.

### EchoLink in `GET /status`

`GET /status` reports EchoLink state under `echolink` (other fields omitted):

```json
{
  "echolink": {"login":"logged_in","callsign":"KX7ABC-L","error":null,"peers":[
    {"call":"*ECHOTEST*","node":9999,"state":"connected","talking":false,"up_secs":42,"notice":null}
  ]},
  "echolink_enabled": true
}
```

| Field | Meaning |
|---|---|
| `login` | `logged_out`, `logging_in`, `logged_in`, or `failed`. |
| `callsign` | The node's EchoLink callsign. |
| `error` | Human-readable reason if not logged in; `null` otherwise. |
| `peers` | Connected stations in the order they were dialed. |
| `call`, `node` | Station callsign and node number from the directory. Unverified; render as plain text. |
| `state` | `connecting`, `connected`, or briefly `closed` before removal. |
| `talking` | `true` while the station is sending audio. |
| `up_secs` | Seconds since the station answered (`null` while connecting). |
| `notice` | Human-readable notice when outbound audio was paused (*Stopped sending the net to \*ECHOTEST\* after 10 minutes of continuous talk; it resumes after the next pause.*), or `null`. Contains the directory callsign; render as plain text. |

Passwords are never included. EchoLink has no dedicated event type; state updates arrive as `snapshot` events on `GET /events`.

## Conference bridge

### `POST /bridge`

Updates bridge settings live. All fields are optional; omitted fields retain their current values.

```bash
curl -X POST http://127.0.0.1:8730/bridge -d '{"mode":"handset"}'
curl -X POST http://127.0.0.1:8730/bridge -d '{"mix_minus":false}'
```

| Field | Values |
|---|---|
| `mode` | `"handset"`, `"bridge"`, `"conference"` |
| `mix_minus` | `true` / `false` |
| `include_local_radio` | `true` / `false` |

Unrecognized modes are rejected.

## Audio devices

### `POST /devices`

```json
{ "input": "USB", "output": "USB" }
```

Matches device names by substring. Either field may be omitted.

## Secrets

### `POST /secrets`

Used when `[secrets] source = "control"`.

```bash
curl -X POST http://127.0.0.1:8730/secrets \
     -d '{"username":"<node>","secret":"<password>"}'
```

!!! info "The reply never echoes the credential"

    On success, the handler returns a literal `{"ok":true}` rather than serializing a response struct, ensuring secrets cannot leak into responses. Malformed bodies (such as a numeric secret) return a fixed message with no quoted input: `400 {"error":"bad request: expected {\"username\": \"…\", \"secret\": \"…\"}"}`. Nothing about this request is logged.

## Settings

`GET /settings` serves the settings page (with `/settings.js`); the endpoints below back the UI. Every `POST` requires `Content-Type: application/json` and a loopback or bound-address `Host` (see [Conventions](#conventions)); no `Access-Control-*` headers are sent. When no settings store is attached (for example, in a test harness or embedded controller), `GET /settings/state` and the four `POST` routes return `503 {"error":"settings are not available on this node"}`, while the HTML and JS remain served.

### `GET /settings/state`

```json
{
  "disk":     { "listener.bind": "0.0.0.0:4569", "bridge.mode": "bridge", "links.\"2000\".shape": "wt-guest", "credentials.source": "file", "wireguard.key_ref": "WIREGUARD_PRIVATE_KEY" },
  "running":  { "listener.bind": "0.0.0.0:4570", "bridge.mode": "conference", "links.\"2000\".shape": "wt-guest", "credentials.source": "file", "wireguard.key_ref": "WIREGUARD_PRIVATE_KEY" },
  "pending":  { "restart": ["listener.bind"], "apply": ["bridge.mode"] },
  "live":     ["bridge.", "parrot.", "audio.input", "audio.output", "m17.enabled", "m17.reflectors"],
  "credentials": {
    "node": "set", "portal": "unset", "discord": "set",
    "links": { "2000": "set" },
    "peers": { "allstar-public": "set" }
  },
  "credential_source": "file",
  "credential_file": "/etc/iaxnode/credentials.toml",
  "etag": "9f3a1c0b7e2d4455",
  "file": { "path": "/etc/iaxnode/node.toml", "writable": true },
  "restart": { "busy": false, "why": null },
  "node_id": "12345",
  "registered": true,
  "feature": { "discord": true }
}
```

| Field | Meaning |
|---|---|
| `disk` / `running` | Current on-disk and running configuration as flat maps of dotted key paths to values. `[secrets]` maps to `credentials.source` / `credentials.file`; `[wireguard] secret_ref` maps to `wireguard.key_ref`. Unset keys are omitted. |
| `pending` | Paths differing between `disk` and `running`, grouped into `apply` (can apply live) and `restart` (requires restart). |
| `live` | Path prefixes that apply live. All other paths require a restart. |
| `credentials` | Presence indicators only: `"set"` or `"unset"`, never secret values. |
| `etag` | Pass back in `POST /settings` to detect concurrent file modifications. |
| `file.writable` | Whether the daemon can write to `node.toml`'s parent directory. |
| `restart.busy` / `restart.why` | Whether a restart would disrupt active sessions, and a summary string (e.g., `"2 calls, 1 link"`). |

No key or value returned by this route contains `secret`, `password`, or `token`.

### `POST /settings`

```json
{"etag":"9f3a1c0b7e2d4455","patch":{"bridge.mode":"conference","listener.bind":"0.0.0.0:4571"},"acknowledge":[]}
```

`etag` must match the value from the last `GET /settings/state` or `POST /settings` response. `patch` maps dotted key paths to new values; `null` removes an optional key or optional table (e.g., `"register": null`). Unknown paths are rejected (`unknown setting "<path>"`), and `wireguard.*` is read-only. `acknowledge` lists confirmation keys requested by an earlier response.

```json
{"ok":true,"applied":["bridge.mode"],"on_restart":["listener.bind"],"etag":"1c0b7e2d44559f3a"}
```

`applied` lists paths updated in the running daemon; `on_restart` lists paths written to disk pending restart. If a live apply fails after writing `node.toml`, the response includes `"apply_error":"<message>"` and those paths remain in `pending.apply`. Patching a `pending.apply` path to its existing on-disk value applies it live without rewriting the file and returns the same `etag`.

| Status | Body | Condition |
|---|---|---|
| `400` | `{"error":"bad request: <detail>"}` | Invalid settings patch body. |
| `400` | `{"error":"<sentence>","field":"<path>"}` | Per-field validation failed; includes `"acknowledge":"<key>"` if confirmation allows it. |
| `400` | `{"error":"<message>"}` | Resulting config failed validation; nothing was written. |
| `409` | `{"error":"node.toml changed since the page loaded","conflict":true}` | File changed since `etag` was read; nothing was written. |
| `500` | `{"error":"cannot write <path>: <io error>"}` | Target directory is not writable. |

Confirmation keys: `control.bind.public`, `listener.auth.off`, `dtmf.enabled`, `bridge.include_local_radio`, `announce.cw_keys_when_idle`, `discord.mic_timeout.off`, `discord.approvers.remove`, `m17.codec_dirs`, and `announce.tts.binary` (which must also be an absolute path to an existing file). Two changes are never permitted even with acknowledgment: binding `control.bind` to a wildcard address (`control.bind: a wildcard bind (0.0.0.0 or ::) is refused — it exposes an unauthenticated keying port on every interface`), and modifying `control.bind` from a non-loopback peer (`control.bind: may only be changed by a request from this host (a loopback peer)`), determined by the TCP peer address rather than the `Host` header.

### `POST /settings/credential`

```json
{"name":"node","value":"<password>"}
```

`name` must be `node`, `portal`, `discord`, `link:<node>`, or `peer:<username>` (`peer:node`, `peer:portal`, `peer:discord`, and a peer matching this node's own ID are rejected). Send `{"name":"discord","forget":true}` to delete a credential. Passing `"migrate":true` when `[secrets] source` is not `file` writes all currently loaded credentials to `credentials.toml` and switches the source to `file`. Credentials are written to disk before updating the running daemon so they survive a crash between the two steps.

!!! info "The reply is always the bare `{"ok":true}`"

    Errors identify only the credential name, never its value: `{"error":"unknown credential \"x\""}` or `{"error":"credential \"node\" needs a value"}` (`400`), and `{"error":"credential \"node\" could not be saved: cannot write <path>: <io error>"}` or `{"error":"credential \"node\" could not be removed: <detail>"}` (`500`). Nothing about this request is logged.

### `POST /settings/portal/test`

Body: `{}`. Mints and discards a web-transceiver token using the portal credentials currently **running** in the daemon (no call or UDP traffic). Returns `{"ok":true}` or `409 {"error":"portal/token error: …"}`. Because saved portal passwords take effect on restart, the workflow is *set → restart → test*.

### `POST /settings/restart`

Body: `{}` or `{"disconnect":true}`. Restarts the daemon in place by re-executing the binary with its original arguments, preserving the PID. Returns `409 {"error":"restart refused: this node is on a net (2 calls, 1 link)","busy":true}` while calls, links, or a Discord bridge session are active unless `disconnect` is `true`. Sends `{"ok":true}` before closing the port; poll `/status` to detect when the node is back up.

## Lifecycle

### `POST /shutdown`

Stops the daemon cleanly, equivalent to `SIGINT` or `SIGTERM`.

## Everything else

Any unrecognized path returns `404` with `{"error":"not found"}`.

## Who may call what

Loopback console requests are allowed on all routes by default. Signed-in admins may call all routes, subject to step-up verification within `[web] step_up_minutes` for the following routes (otherwise returning `401 {"error":"reauth_required"}`):

| Route | Reason |
|---|---|
| `POST /secrets` | Sets a credential |
| `POST /settings`, `POST /settings/credential` | Modifies configuration or credentials |
| `POST /settings/restart`, `POST /shutdown` | Restarts or stops the node |

Listeners (`viewer`) cannot call any control routes. `GET /style.css`, `GET /auth.css`, `GET /auth.js`, and `GET /favicon.ico` require no authentication.
