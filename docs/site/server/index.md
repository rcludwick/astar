---
icon: lucide/server
---

# astar-server

`astar-server` is the **node daemon**: a headless, long-running process that
holds one IAX2 station open, answers inbound calls, optionally registers with
the AllStarLink registrar, and bridges connected peers.

It is AllStarLink-first (speaking the `app_rpt` link-layer dialect and
node-to-node `ilink` semantics) over standard IAX2. It uses the same engine as
the [macOS app](../macos/index.md), without a UI.

!!! warning "Work in progress: read before deploying"

    The daemon runs against live nodes, but it is **not finished** and is not a
    drop-in `app_rpt` replacement. Known gaps and their tracking items:

    | Gap | Item |
    |---|---|
    | Inbound authentication is not wired to config. `IncomingCallPolicy` supports MD5 challenge/validate, but `node.toml` has no credentials map, so the practical default is an **open listener**. | `iax-12fb` |
    | The D-Star keying guard is a runtime check in the controller, not a build-level one. Cargo feature unification compiles D-Star into the daemon even though its manifest does not ask for it. | `iax-d9f4` |
    | Node-to-node link control (`*3` / `*2` / `*1`) is not at parity with AllStar. | `iax-d829` |
    | In-band DTMF from RX/mic is not decoded into the command mapper; DTMF commands arrive over the control channel only. | `iax-72df` |
    | `/events` is not flushed per frame, so the status page lags roughly 3 s. | `iax-5562` |

    These pages document **what exists today** so contributors picking up one of
    these items can see the current architecture without reading 6,400 lines of
    Rust first. Unfinished behavior is noted inline.

## What it does

* **Inbound IAX2 listener** on UDP 4569 with configurable bind address, answer
  policy, call cap, authentication policy, and optional caller allowlist.
* **Registration** with an upstream registrar so your node is reachable by
  number.
* **Node-to-node links**: connect (`*3`), monitor (`*2`), and disconnect (`*1`).
* **M17 reflector monitor**: links to one module of an M17 reflector,
  receive-only, from Discord (`/dial m17`) or `POST /m17`. Disabled until
  `node.toml` has an `[m17]` section. The node never sends voice to the
  reflector, but received audio is relayed to every AllStar node and EchoLink
  station linked to this node, and a linked radio transmits it. See the warning
  in [Configuration](configuration.md#m17-receive-only-m17-reflector-monitor).
* **Conference bridge**: mix-minus by default so each member hears everyone
  except themselves; switchable live between handset, bridge, and conference
  topologies.
* **Voice / CW announcements**: periodic station ID and per-event announcements
  (incoming call, hangup, registered, answered), optionally via a TTS binary.
* **DTMF command execution**: disabled by default because enabling it allows
  *any* connected member to control your links.
* **Control channel**: HTTP for commands, Server-Sent Events for a live stream,
  and a read-only status page.

Additional features covered on dedicated pages:

* **[EchoLink](echolink.md)**: sign in to the EchoLink directory and dial
  stations into the conference.
* **[Discord bridge](discord.md)**: listen-only Discord voice channel with slash
  commands to control node links.
* **[The public page](listening.md)**: read-only status page with optional live
  net audio.
* **[Recording](recording.md)**: save every transmission through the node to its
  own file.
* **[Net recordings](nets.md)**: browse nets recorded by
  [`astar-netrec`](../netrec.md) as a conversation with SSTV images and video.
* **[Packet log](packet-log.md)**: capture live call voice packets for
  debugging.
* **[Signing in](admin.md)**: passkey authentication for admin pages.

## Running it

```bash
cp deploy/node.toml.example node.toml   # then edit it
just node                               # astar-server serve --config node.toml
```

Directly, without `just`:

```bash
astar-server serve --config node.toml   # HTTP + SSE control channel
astar-server tui   --config node.toml   # interactive stdin menu
```

Two subcommands share one config file:

| Subcommand | What it is |
|---|---|
| `serve` | The daemon. Runs the control channel and node loop until `SIGINT`, `SIGTERM`, or `POST /shutdown`. |
| `tui` | Interactive terminal menu over the same controller, useful for local bring-up. |

Argument parsing is hand-rolled rather than `clap`: the binary accepts only a
subcommand, `--config <path>`, and `--help`.

If the config path does not exist, `serve` writes a commented template there and
continues with safe defaults rather than exiting, avoiding a crash loop under
`--restart=always`.

## Credentials never touch node.toml

!!! danger "The config file is secret-free by design"

    `node.toml` carries **no passwords and no tokens**. Credentials live in
    `credentials.toml` beside it (mode `0600`, written by the settings page),
    arrive from environment variables, or are POSTed to the loopback control
    port, according to `[secrets] source`. The `[portal]` section names an
    account, never a password.

    Secrets are connect/init arguments only: they are never stored on a station,
    never included in snapshots, events, or errors, and never logged. Do not put
    a password in an example config, bug report, or screenshot.

    See [Configuration](configuration.md#secrets).

## Keying is operator-supervised

!!! danger "`POST /key` is remote keying"

    The control channel can key the transmitter. Bind it to **loopback**
    (`127.0.0.1`), as every example here does, and treat a key command as a
    deliberate action by a licensed operator rather than an automated timer.

    `POST /key` is **refused outright while a D-Star session is active**: D-Star
    must never be keyed remotely by this daemon. The guard is `key_refusal` in
    `controller.rs`, checked on every `NodeCommand::Key`. See
    [Control API](control-api.md#ptt).

    IAX2 and the console's own M17 client session are remotely keyable. The
    node's M17 *monitor* has no transmit path toward the reflector, and
    `POST /key` cannot reach it. Audio received by the monitor is still relayed
    to the node's AllStar and EchoLink members, and their radios transmit it.

## Reading the link log

Each AllStarLink link logs four lifecycle events to stdout: call start, codec
negotiation, link up, and link end. Output goes wherever your service manager
directs stdout. In the standard `iaxnode` container, read it with:

```bash
podman logs --since 1h iaxnode | grep astar_iax::link
```

If the container logs to journald (`--log-driver journald`), the same lines
appear in the journal and persist across restarts:

```bash
journalctl CONTAINER_NAME=iaxnode --since today | grep astar_iax::link
```

Every line starts with the same four fields so you can track an individual link
when several are active simultaneously:

| Field | Means |
|---|---|
| `direction` | `in` when the far node called this one, `out` when this node dialed it. |
| `peer` | The far end's IP address and UDP port. |
| `node` | The node number the caller claims to be (`in`), or the number this node dialed (`out`). `?` when a caller sent neither a number nor a username. Caller-supplied text is truncated to 64 characters, with control characters and spaces replaced by `?`. |
| `call` | This node's call number for the link, distinguishing multiple links from one address. |

Example of an inbound link that hangs up after ~2.5 seconds (timestamps
shortened):

```text
02:58:55.053Z  INFO astar_iax::link: link starting direction=in peer=203.0.113.7:4569 node=1999 call=1
02:58:55.053Z  INFO astar_iax::link: link codec settled direction=in peer=203.0.113.7:4569 node=1999 call=1 codec=ulaw
02:58:55.054Z  INFO astar_iax::link: link up direction=in peer=203.0.113.7:4569 node=1999 call=1 setup_ms=0
02:58:57.512Z  INFO astar_iax::link: link ended direction=in peer=203.0.113.7:4569 node=1999 call=1 ended_by=them cause="Normal Clearing" duration_s=2.5 was_up=true
02:58:57.512Z  WARN astar_iax::link: short link: it ended less than 10 s after coming up direction=in peer=203.0.113.7:4569 node=1999 call=1 ended_by=them duration_s=2.5
```

Event details:

* **`link starting`** is logged immediately when dialing out. For inbound calls,
  it is logged after the caller proves address ownership via a *call token*. The
  node replies to an initial request with a token that the caller must echo back
  on its next request. Token age is counted in whole seconds up to 10 (valid for
  10–11 seconds after issuance, bound to that address and call). Until the token
  returns, the node holds no state and logs nothing, preventing scanners or
  spoofed addresses from consuming resources or filling the log. An invalid or
  expired token is rejected immediately. If call tokens are disabled,
  `link starting` is logged as soon as the call arrives. Calls rejected for a
  bad request or unknown user log `rejecting inbound call` under target
  `astar_iax::listener` with the `cause`.
* **`link codec settled`** names the agreed voice codec using Asterisk
  spellings: `ulaw`, `alaw`, `gsm`, `slin`, or `slin16`.
* **`link up`** indicates the call was answered and audio can flow. `setup_ms`
  is elapsed time since `link starting`, including network round trips and
  authentication on outbound calls.
* **`link ended`** reports how the link closed:
    * `ended_by` is `us` when this node initiated hangup (operator, DTMF or
      Discord command, reject, or server shutdown), `them` when the far end sent
      a hangup or reject, and `timeout` when the far end stopped responding.
    * `cause` is the hangup or reject cause text if provided (such as
      `"Normal Clearing"`). Otherwise it describes the local reason:
      `"peer timed out (in Active)"` for a silent peer while active, or
      `"hung up locally"` for a local hangup without a reason. Peer-supplied
      cause text is truncated to 64 characters with control characters replaced
      by `?`.
    * A hangup counts as `us` as soon as this node initiates teardown on the
      wire. When disconnecting an AllStar node, this node first sends
      `!!DISCONNECT!!` and waits 250 ms before sending the hangup. If the far
      node hangs up during that wait, the log still records `us` with our cause.
      Only a hangup arriving while this node had not started teardown records
      `them`.
    * `duration_s` is how long the link was up in seconds. For calls that never
      came up, it measures from `link starting` and `was_up` is `false`.
* **`short link`** is a warning logged alongside `link ended` when an
  established link lasted less than 10 seconds. Search for this when diagnosing
  dropping links:

    ```bash
    podman logs iaxnode | grep 'short link'
    ```

    The `link ended` line immediately above it shows who ended the link and why.

The log never contains node secrets, passwords, or call tokens. Nothing is
logged per audio packet, so a day-long link produces four lines.

## Working on it

The crate is `crates/astar-server` (~6,400 lines of Rust). File layout:

| File | Lines | What is in it |
|---|---:|---|
| `controller.rs` | 2278 | Node loop and every `NodeCommand`. Start here for core behavior. |
| `http.rs` | 553 | Request router and JSON responses. One arm per route. |
| `main.rs` | 372 | Argument parsing, config load, station construction, mode dispatch. |
| `tui.rs` | 303 | Interactive menu over the same controller as `serve`. |
| `dtmf_commands.rs` | 254 | DTMF sequence to `NodeCommand` mapping. |
| `secrets.rs` | 245 | Runtime secret injection; nothing written to disk. |
| `server.rs` | 196 | HTTP listener and `/events` SSE path, ahead of the router. |
| `sse.rs` | 169 | Event serialization for the SSE stream. |
| `config.rs` | — | `node.toml` deserialization; one struct per section. |
| `m17_directory.rs` | — | `[m17]` reflector name resolution (`host:port`): operator table, then bundled or file directory. |
| `template.rs` | 85 | Commented config template written when the config file is missing. |

Tests live in `crates/astar-server/tests/config_bootstrap.rs`,
`serve_wiring.rs`, and unit tests inside the source files:

```bash
cargo test -p astar-server
```

The controller is driven by a single pump rather than threads per connection. A
behavior change typically adds a `NodeCommand` arm, a route in `http.rs`, and a
menu entry in `tui.rs`.

Three invariants that changes must preserve:

* **Secrets are in-args only.** They never reach a `Station`, snapshot, event,
  error, or log line. `secrets.rs` enforces this boundary.
* **The `key_refusal` guard stays.** `POST /key` must refuse while
  `dstar_active`. `iax-d9f4` tracks making this structural instead of a runtime
  check; until then, the runtime check enforces it.
* **The M17 monitor stays receive-only.** `POST /m17` and `/dial m17` accept a
  reflector *name*, never an address, and `M17Action` has only `monitor` and
  `disconnect`. The monitor lives in `astar-console`, where
  `tests/m17_monitor.rs` and `tests/m17_monitor_vocabulary.rs` fail if it ever
  sends anything other than control packets.

## Next steps

* [Configuration](configuration.md) — every section of `node.toml`.
* [Control API](control-api.md) — the HTTP and SSE surface.
* [Building astar-server](../build/server.md) — the build itself.
