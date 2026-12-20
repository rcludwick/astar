---
icon: lucide/settings-2
---

# Configuration

`astar-server` reads one TOML file, conventionally `node.toml`. Start from the
repository template:

```bash
cp deploy/node.toml.example node.toml
```

!!! danger "Keep credentials out of this file unless it is private"

    `[secrets]` declares *where* credentials come from. By default they live in
    `credentials.toml` beside this file (mode `0600`, written by the
    [settings page](#the-settings-page)), in environment variables, or are
    POSTed to the loopback control port at runtime. The one exception is
    `source = "config"` for a single-file deployment, where credentials sit
    under `[secrets]` in `node.toml`, which must be mode `0600` (the node warns
    at startup if it is not). See [Secrets](#secrets).

Two sections are required (`[listener]` and `[control]`), along with `[secrets]`
to specify where credentials live. All other sections are optional.

## A minimal config

`bind = "0.0.0.0:4569"` is an **internet-reachable** socket once UDP 4569 is
forwarded, on a daemon that can bridge a local radio and key a transmitter.
Start closed:

```toml
[listener]
bind          = "0.0.0.0:4569"
answer        = "auto"
max_calls     = 2
auth          = "required"                  # (1)!
allowed_nodes = ["<node id allowed to call you>"]   # (2)!

[control]
bind = "127.0.0.1:8730"

[secrets]
source = "file"
```

1.  Every inbound caller is MD5-challenged against the secret provisioned for
    that node ID: a bare `"<NODE>"` key in `credentials.toml`, or
    `ALLSTAR_PEER_<NODE>` under `source = "env"` (see [Secrets](#secrets)).
    Unknown usernames are rejected.
2.  An independent gate: callers whose node ID is not on the list are rejected
    at call setup before answer. Replace the placeholder; leaving it as-is
    rejects all callers.

!!! danger "`auth = "off"` with no allowlist is an open node"

    Omitting `allowed_nodes` while setting `auth = "off"` admits **every caller
    on the internet**, limited only by `max_calls`. Use this only for a closed
    lab network or a loopback bind:

    ```toml
    [listener]
    bind = "127.0.0.1:4569"   # loopback only
    auth = "off"
    ```

    Use it on a public bind only if you explicitly intend to run an open node.

## `[listener]` — the inbound socket

| Key | Values | Meaning |
|---|---|---|
| `bind` | `"0.0.0.0:4569"` | Address and port for the IAX2 socket. Forward UDP 4569 from the internet for inbound calls. |
| `answer` | `"auto"` \| `"manual"` | Answer inbound calls automatically, or wait for `POST /answer`. |
| `max_calls` | integer | Cap on simultaneous inbound calls. |
| `auth` | `"required"` \| `"optional"` \| `"off"` | Authentication policy for **inbound** callers. |
| `allowed_nodes` | list of node IDs | Optional allowlist. **Omitted or empty admits all callers**, subject to `auth` and `max_calls`. Callers not on a non-empty list are rejected at call setup, before answer. Set this unless you intend to run an open node. |

## `[register]` — register with a registrar

Optional. Omit the section if the node should not register.

```toml
[register]
peer    = "<registrar-ip>:4569"
node_id = "<your node number>"
```

`peer` is the registrar address (take the host from your existing `rpt.conf`
`register => <node>:<pw>@<HOST>` line). `node_id` is your node number and the
registration username. **The password does not go here**; see
[Secrets](#secrets).

## `[control]` — the control channel

```toml
[control]
bind = "127.0.0.1:8730"
```

Keep this bound to loopback. Commands and secrets are POSTed here, and it can
key the transmitter. See [Control API](control-api.md).

A wildcard `bind` (`0.0.0.0` or `[::]`) is a startup error because it exposes
the keying port on every interface. Containers whose published port arrives on
their own network interface rather than loopback (such as the nodebench rig or
smoke-test image) set `allow_wildcard_bind = true` alongside `bind`. That key is
for sealed containers only; the settings page never offers it and never accepts
a wildcard bind.

`loopback_login` (default `false`): requires peers on loopback addresses to sign
in. By default loopback is treated as the built-in console admin; see
[Signing in](admin.md#settings).

## `[bridge]` — audio topology

Absent means `mode = "bridge"`.

| Key | Default | Meaning |
|---|---|---|
| `mode` | `"bridge"` | `"handset"` (1:1 with the local radio), `"bridge"` (pure conference, local radio off), or `"conference"` (the same mix-minus engine). |
| `mix_minus` | `true` | Each member hears everyone except itself. `false` gives a full mix where members hear themselves (useful for loopback testing). |
| `include_local_radio` | `false` | Add the local microphone as a conference source and feed the local speaker the sum of all members. |

The topology can be changed live with `POST /bridge`.

**Jitter buffer (40 ms base delay).** The bridge mixes every 20 ms. Because
packets from linked nodes or callers arrive with network jitter, the bridge
maintains a per-member reorder buffer for each AllStarLink and IAX2 member,
starting at two packets (40 ms) deep and playing packets in sender timestamp
order. Audio passes through the bridge 40–60 ms later, absorbing up to 40 ms of
late arrival without glitches. When packets arrive later than that, the buffer
grows by as much as they are late, up to 200 ms, so a stall followed by a burst
is played a little later rather than lost; after each transmission with no late
packets it gives back half of what it grew. Each transmission resets alignment on its
first packet so latency does not accumulate across overs. Missing packets play
as 20 ms of silence. This buffer has no configuration keys. Parrot mode
(`mode = "parrot"`) records callers directly as packets arrive without this
buffer.

## `[audio]` — device selection

Optional; omit for system defaults.

```toml
[audio]
input   = "USB"     # substring match on the device name
output  = "USB"
backend = "cpal"    # or "none" for a headless host with no audio devices
```

`backend = "none"` selects a hardware-free null backend for containers or
headless servers.

## `codec_policy` — codec negotiation

A top-level key, not a section. **`"prefer_slin16"` is the default**; omit it
to negotiate wideband:

```toml
codec_policy = "prefer_slin16"
```

| Value | Accepts on answered calls (best first) | Offers on placed calls |
|---|---|---|
| `"ulaw_only"` | µ-law, A-law, GSM (pre-slin wire behavior) | µ-law, A-law |
| `"allow_slin"` | µ-law, A-law, slin (slin only if peer requests it), GSM | µ-law, A-law, slin |
| `"prefer_slin"` | slin, µ-law, A-law, GSM | slin, µ-law, A-law |
| `"prefer_slin16"` | slin16, slin, µ-law, A-law, GSM (**default**) | slin16, slin, µ-law, A-law |

`prefer_slin` negotiates 8 kHz 16-bit linear audio (~128 kbps) with peers that
allow it (ASL3: `allow = slin`) and falls back to µ-law. `prefer_slin16` adds
16 kHz wideband linear (~256 kbps) and switches the station's capture, playback,
and mixing pipeline to 16 kHz.

**µ-law-only nodes are still answered in µ-law.** Negotiation honors the
caller's requested FORMAT whenever the node supports it. A ClearNode or ASL3
peer that speaks only µ-law gets µ-law on a `prefer_slin16` node and can share a
conference with wideband clients (each leg resamples at its codec edge). A
caller requesting µ-law receives µ-law even if it lists `slin16` in its
CAPABILITY, because CAPABILITY indicates transcoding support rather than
preference for the link. Callers that explicitly request `slin16` (including
astar clients) are answered in `slin16`.

Set `codec_policy = "ulaw_only"` on bandwidth-constrained links; each wideband
leg uses roughly twice the bandwidth of `slin` and eight times that of µ-law.

**GSM is accepted on inbound calls and never offered on outbound calls.** Some
older AllStar nodes allow only GSM 06.10 (`disallow=all / allow=gsm`). Every
policy accepts GSM as its last choice on inbound calls so those nodes can
connect, and the FORMAT rule still applies if the caller requests GSM. No policy
offers GSM on outbound calls (including `"ulaw_only"`), so a remote node cannot
select GSM over a better shared codec. Consequently, GSM-only nodes must dial
in; they cannot be dialed from here. The node expects one 20 ms GSM frame
(33 bytes) per voice packet; packets containing two frames are not supported and
are dropped with a warning.

A peer with no codec in common with the policy is rejected at call setup with
CAUSE `Unable to negotiate codec` and CAUSECODE 65 (matching Asterisk). astar
implements µ-law, A-law, slin, slin16, and GSM only; a peer offering only G.729
is rejected. Likewise, if a dialed node answers with a format the policy did not
offer, the link is hung up with the same cause.

## `[announce]` — voice and CW announcements

Optional. Configures periodic station ID and per-event announcements.

```toml
[announce]
enabled          = true
id_mode          = "cw"      # "cw" (Morse), "tts", or "off"
id_interval_secs = 600       # 0 or omitted disables the periodic ID
cw_wpm           = 20
cw_tone_hz       = 800.0
cw_keys_when_idle = true

[announce.tts]
enabled    = true
binary     = "piper"
voice      = "/path/to/voice.onnx"
timeout_ms = 4000
gain_db    = -6.0            # negative attenuates a voice that renders hot

[announce.events.incoming_call]
enabled     = true
destination = "to_air"       # "to_air" or "to_monitor"
```

Event names are `incoming_call`, `hangup`, `registered`, `register_failed`, and
`answered`.

Because `[announce.tts] binary` executes an external program, the settings page
applies the same restrictions as `[m17] codec_dirs`: it accepts only an absolute
path to an existing file (a bare name like `"piper"`, resolved via `PATH`, can
only be set directly in `node.toml`), and changing it requires confirmation.
Clearing it in the settings page restores the default `"piper"`.

!!! warning "`cw_keys_when_idle` transmits"

    A periodic station ID that keys the transmitter is an RF transmission.
    Configure it as the licensed operator responsible for the station, and know
    what your node is connected to.

## `[dtmf]` — DTMF command execution

Disabled by default.

```toml
[dtmf]
enabled                = true
inter_digit_timeout_ms = 3000
```

!!! warning "Enabling this lets any connected member command your links"

    DTMF `*` sequences map to link commands (`*1`/`*2`/`*3`). Enable this only
    if every conference member should be able to connect and disconnect links.

## `[links]` — per-target dial profiles

```toml
[links."55553"]
shape = "standard"    # or "wt-guest"
```

`"wt-guest"` uses the AllStarLink web-transceiver guest shape, required for app
nodes whose guest context exposes only the WT extension. It requires a
`[portal]` section.

## `[portal]` — AllStarLink portal account

Required only for `wt-guest` link dials, which need a freshly minted
web-transceiver token.

```toml
[portal]
user           = "<your portal callsign>"
node           = "<a node the account owns>"
credential_env = "ALLSTAR_PORTAL_PASS"
auth           = "appauth-first"   # the default; see below
```

`credential_env` is the **name of an environment variable**, not the password.
Its value is resolved once at startup and never logged.

Each `wt-guest` dial signs in with this account to get a one-time token, by
one of two sign-ins:

* **AppAuth**, AllStarLink's app sign-in (standard ASL002): a request to
  `https://api.allstarlink.org/v1/appauth/request` with the callsign and
  password. The call then carries `<token>/<CALLSIGN>` as its caller name.
* **Web Transceiver**: the portal's token, from the documented
  `/api/v2/auth-wt-legacy` API, then the older page scrape when `node` is set.

`auth` chooses which:

| Value | What it does |
| --- | --- |
| `"appauth-first"` (default) | AppAuth; the Web Transceiver token only if AppAuth fails for any reason (refused, rate-limited, unreachable). |
| `"wt-first"` | The Web Transceiver token; AppAuth only if that fails. This is the macOS app's default. |
| `"appauth-only"` | AppAuth alone; the Web Transceiver endpoints are never contacted. |
| `"wt-only"` | The Web Transceiver token alone; AppAuth is never contacted. Stops working on 2027-06-03. |

Any other value stops the node at startup with a message naming the four.
The settings page edits it as **Sign-in method** on the Linking card, and a
change applies at once: the next dial and **Test the running credentials**
use it, with no restart.

Nothing new goes in this section for AppAuth beyond `auth`. AppAuth also
wants a per-installation identifier, which the server makes on its first start
and keeps in `appauth-client-id` in the state directory (`$STATE_DIRECTORY`, or
`state/` beside `node.toml`). It is a random UUID, not a credential:
AllStarLink uses it only to rate-limit (one request a second, at most three
unused tokens per account). Delete the file to get a new one.

AllStarLink stops issuing Web Transceiver logins on **2027-06-03**; after that
AppAuth is the only way in, and the default keeps working unchanged.

If both sign-ins fail, the dial goes ahead without a token and the far node
hangs up about a second after answering. The settings page's **Test the
running credentials** button runs the same two sign-ins without dialling.

Under `[secrets] source = "file"`, the password comes from the `portal` key in
`credentials.toml` and `credential_env` is not read.

## `[wireguard]` — link transport

Optional. Absent means plain UDP. When present, the link runs over a userspace
WireGuard tunnel.

## `[m17]` — receive-only M17 reflector monitor

Optional and **disabled unless present**. When configured, `/dial m17` from
[Discord](discord.md) and [`POST /m17`](control-api.md) can link the node to one
module of an M17 reflector as a **receive-only monitor**. Reflector audio is
mixed into the conference; the only packets sent to the reflector are link
control packets (connect, keepalive reply, and disconnect).

!!! warning "What the reflector carries goes out on the air"

    The monitor is receive-only toward the reflector and never transmits voice
    to it. However, received audio is mixed into this node's conference and
    relayed to every linked AllStar node and EchoLink station. Any linked node
    with a radio puts that audio on the air.

    Link only reflectors whose traffic you are authorized to rebroadcast, and
    follow your license's retransmission rules.

    Specifically: a node or handset that dialed in receives the conference mix
    continuously and hears the reflector immediately. A link this node dialed in
    transceive, and an EchoLink station, receive the mix whenever someone else
    on the conference is talking (including the reflector). A link dialed as
    monitor-only (`*2`) never receives audio. The admin page, settings page,
    `POST /m17`, and Discord's `/dial m17` all display this warning along with
    the current connected count, and the node logs the same count when the
    reflector accepts the link.

```toml
[m17]                    # OPTIONAL. Absent = M17 off. Receive-only: no key here can transmit.
enabled   = true         # default true when the section exists
directory = "bundled"    # "bundled" | an absolute path to a JSON file | omit (table only)
codec_dirs = []          # extra libcodec2 directories, default empty — restart-tier, code-loading
[m17.reflectors]         # default empty. "NAME" = "host[:port]", port default 17000
"M17-XYZ" = "m17.example.net:17000"
```

| Key | Default | Meaning |
|---|---|---|
| `enabled` | `true` | `false` keeps the section present but refuses all dials. |
| `directory` | absent | Fallback lookup for reflector names after `[m17.reflectors]`. `"bundled"` uses the compiled-in snapshot; an absolute path loads a JSON file in the same format. Absent restricts dialing to `[m17.reflectors]`. |
| `codec_dirs` | `[]` | Extra directories searched for `libcodec2` before system defaults. Read once at startup because it controls library loading. |
| `[m17.reflectors]` | empty | Operator-defined reflectors: `"NAME" = "host[:port]"` (default port `17000`). Checked first, overriding the directory. Names are 3–8 letters, digits, or `-`, case-insensitive. IPv6 literals are rejected. Entries here have no module list, so any module letter is allowed. |

Invalid entries in `[m17.reflectors]`, a `directory` value that is neither
`"bundled"` nor an absolute path, or a non-absolute `codec_dirs` entry cause a
startup error. A missing or unparseable directory **file** does not: the node
logs one line and continues with `[m17.reflectors]` alone.

**On the settings page.** The **M17** card (`/settings#m17`) edits this section.
The enable switch and `[m17.reflectors]` apply on the next dial without a
restart (an active monitor remains up until hung up). `directory` and
`codec_dirs` require a restart, and adding a `codec_dirs` entry prompts for
confirmation because it controls which shared library the node loads. Saving a
new `[m17]` section requires explicitly setting the enable state, so adding a
reflector on a node without M17 enabled leaves M17 off until switched on.

!!! danger "No key here can transmit"

    This section has no `callsign`, `transmit`, `ptt`, `contributes`, `arm`,
    `secret`, `token`, or `password` key, and `deny_unknown_fields` makes any
    unknown key a startup error. Callsigns are not configured here: a Discord
    dial uses the dialer's registered callsign, and `POST /m17` requires one in
    the request body.

**Codec 2.** M17 voice is Codec 2 at 3200 bit/s. By default `astar-server`
decodes it with astar's own Codec 2, which is built into every build and
needs no library. If `[vocoder] m17 = "codec2"` picks the Codec 2 reference
instead (the LGPL library), the node loads `libcodec2` at runtime: the
container image installs Debian's package; elsewhere, install `libcodec2` or
point `codec_dirs` to it. With the reference picked, M17 switched on and no
library found, the node refuses to start (see `[vocoder] m17` below).

**The bundled directory** is a dated snapshot of the M17 rows from the
[hamcall-db](../about/reflector-data.md) reflector list, compiled into the
binary. The node never fetches the list over the network. `GET /status` reports
the snapshot date as `m17.directory_generated` while a monitor is active;
`ci/fetch-m17-reflectors.sh` regenerates it. Each row stores only name, host,
port, and module list. Data license is CC BY 4.0:

> Reflector data provided by DVRef — <https://dvref.com/>

**Current limitations.** There is no jitter or reorder buffer, so poor network
paths produce choppy audio. There is no automatic reconnect: a failed link is
torn down and reported once with its reason. Node restarts end the monitor. Only
one monitor can run at a time.

## `[vocoder]` — trusted AMBE vocoder sticks

Optional. Lists the AMBE vocoder sticks (DVstick, ThumbDV, DV3000, or a xombe
stick) this node is
permitted to open, by **USB serial number**. Absent or empty means the node
opens no vocoder port and never scans for one.

```toml
[vocoder]                          # OPTIONAL. Absent = no vocoder is ever opened.
trusted_serials = ["TESTSER1", "TESTSER3=AMBE3003"]  # USB serials, as `vocoder list` shows them
dstar = "dongle"                   # OPTIONAL. "dongle" (default) or "software"
m17 = "astar"                      # OPTIONAL. "astar" (default) or "codec2"
```

| Key | Default | Meaning |
|---|---|---|
| `trusted_serials` | `[]` | Exact USB serial numbers of sticks the node may open. Each is 1–64 printable ASCII characters with no spaces or commas. Duplicates are ignored. Read at startup. A DVstick 33 is written `"SERIAL=AMBE3003"`: only a serial tagged that way is driven as a three-channel AMBE-3003, at 921 600 baud. `=` followed by anything else is a startup error. |
| `dstar` | `"dongle"` | Vocoder backend for D-Star. `"dongle"` uses a trusted stick from `trusted_serials`. `"software"` uses Bruce Perens' software AMBE vocoder, which requires no stick and opens no port. Read at startup. |
| `m17` | `"astar"` | Codec 2 implementation for M17. `"astar"` is astar's own Codec 2, built into every build. `"codec2"` is the Codec 2 reference (LGPL): a system `libcodec2` found at runtime (see `[m17] codec_dirs`), else the copy linked in by the `codec2-static` feature. Both send the same 3200 bit/s voice, so every M17 radio hears either one. Read at startup. The reference is probed (and a missing one refuses to start the node) only when M17 is on; with no `[m17]` section, or `enabled = false`, it is not probed. |

### `[hardware]` — which trusted stick to use

Optional. With more than one trusted stick plugged in, this says which one the
node uses.

```toml
[hardware]                         # OPTIONAL. Absent = Automatic.
vocoder_stick = "TESTSER1"         # "auto" (default) or one serial from trusted_serials
```

`"auto"`, or no `[hardware]` section, is Automatic: a DVstick 30 or ThumbDV
first, then a xombe 3000, then a DVstick 33, then a xombe 3003 (which the node
cannot drive yet and skips); sticks of the same kind go by serial, lowest first. A serial names the only stick the
node tries; if that stick is unplugged or its chip is not supported, the node
uses Automatic and says why. Write the bare serial, without the `=AMBE3003`
tag. A serial that is not in `[vocoder] trusted_serials`, or any unknown key
in `[hardware]`, is a startup error. Read at startup.

A malformed serial or any unknown key in the `[vocoder]` section is a startup error. There
is no `port`, `scan`, or `any` key, so nothing can widen access beyond the
explicit serial list.

**The D-Star vocoder.** D-Star's AMBE 3600×2400 codec is out of patent and can
run in software via `dstar = "software"`. It is included in the static release
(`just server-release`); a plain `cargo build` requires
`--features dstar-soft-ambe`. In a build without that feature,
`dstar = "software"` is a startup error naming the feature rather than falling
back to a dongle. `"dongle"` remains the default when the key is omitted.

**The M17 codec.** With `m17 = "codec2"` and M17 switched on (an `[m17]`
section that is not `enabled = false`), the node tries to open the reference
as it starts: the copy linked in by `codec2-static` (the static release has
it), or else a system `libcodec2` from `[m17] codec_dirs` or the system library
directories. If neither opens, the node refuses to start with a message saying
libcodec2 could not be found, rather than quietly using astar's own.
`m17 = "astar"`, the default, needs neither. A node with no `[m17]` section, or
with `enabled = false`, never probes: `m17 = "codec2"` is just stored there and
the node starts whether or not the reference exists.

System Fusion, NXDN, and DMR use AMBE+2 (covered by US patent 8,359,197 until
2028-05-20), so they always require a hardware stick. Setting `ysf`, `nxdn`, or
`dmr` here is a startup error.

!!! danger "Why the node does not auto-detect sticks"

    A DVstick and a radio's USB CAT/PTT cable often share the same FTDI chip and
    USB ID (`0403:6015`). Opening a serial port raises DTR and RTS, which keys a
    radio's transmitter on a wired CAT/PTT cable. Therefore, the node opens only
    serials listed here. `IAX_THUMBDV_PORT` can narrow selection to one listed
    serial, but cannot add an unlisted port.

**Adding a stick.** Run these commands on the node with the stick plugged in:

```bash
astar-server vocoder list --config node.toml
astar-server vocoder add <serial> --config node.toml
```

`vocoder list` displays each vocoder-class USB device with its serial, kind
(`dvsi` for a DVstick or ThumbDV, `xombe` for a xombe stick), port, and
trust status, plus any trusted serial currently unplugged. It opens no ports.

`vocoder add` first asks you to confirm the device is not a radio CAT/PTT cable
(type `yes`, or pass `--yes` in a script). It opens that port with DTR and RTS
held low and asks for the chip's product ID with a short timeout, in this
order:

1. at 921 600 baud, the speed a DVstick 33 runs at: two product-ID requests,
   one with the parity check a 33 expects at power-up and one without, and
   nothing else;
2. if a DVstick 33 answered, its full handshake at the same speed: the reset
   and a "parity off" request sent with a parity check, the product-ID
   request, and a final reset so the chip is left as it powered up;
3. only if nothing answered at 921 600, the AMBE-3000 probe: reset and
   product-ID requests at 460 800 and then 230 400 baud.

The order matters because bytes sent to a DVstick 33 at a slower speed can
look like a serial break to it, which leaves it deaf until it is unplugged.
The port is closed after each step. The serial is written to `node.toml` only
if an AMBE-3000 or an AMBE-3003 responds:

| Reply | Result |
|---|---|
| `AMBE3000…` (DVstick 30, ThumbDV-class, or a xombe 3000) | Added to `trusted_serials`. Restart the node to use it. |
| `AMBE3003…` from a xombe stick (a xombe 3003) | Recognized, but astar does not support it yet, so it is **not** added. |
| `AMBE3003…` (DVstick 33) | Added to `trusted_serials` as `SERIAL=AMBE3003`, three vocoder channels. Restart the node to use it. |
| Another DVSI chip (`AMBE4020…`, …) | Recognized, but not one astar can drive, so it is **not** added. |
| Anything else, or no reply | Refused with reason (may be a radio cable). |

A xombe stick is never opened at 1200 baud, which would restart it into its
bootloader. Already-trusted serials are reported without opening the port. Writing uses the
same path as the settings page, preserving comments and other keys in
`node.toml`.

`vocoder list` and `vocoder add` require the `vocoder` cargo feature
(`cargo build -p astar-server --features vocoder`), which is off by default
because it requires `libudev` on Linux and is omitted from the published
container image. Without it, `list` finds nothing and `add` responds
"This build has no hardware vocoder support".

**On the settings page.** The **Hardware** card (`/settings#hardware`) lists
trusted serials, says for each whether it is plugged in and what kind of stick it
is, and has a **Stick** picker for `[hardware] vocoder_stick` (Automatic, or one
trusted stick). It allows removing serials or typing one manually (with a
confirmation prompt, since the page cannot probe USB ports; prefer
`vocoder add`; a DVstick 33 typed by hand must carry its `=AMBE3003` tag,
because an untagged serial is opened the way a DVstick 30 is, at a speed that
can leave a 33 deaf until it is unplugged). The **Vocoders** card (`/settings#vocoder`)
has the **D-Star vocoder** selector for `dstar`;
selecting Software in a build without it is rejected on save. Changes take
effect after restart.

**Current usage.** `astar-server` does not yet have a D-Star leg, so `vocoder`
settings currently govern what the station *may* open and which vocoder a future
D-Star connection will use. Both keys are read at startup.

## `[discord]` — a Discord voice channel as a conference member

Optional, behind the `discord` cargo feature. Mirrors this node's conference
into a Discord voice channel (**listen-only**). When `approvers` is set, it also
enables slash commands, an approval workflow, a shared mic, and an admin page.

```toml
[discord]
guild_id   = "123456789012345678"
channel_id = "123456789012345678"
approvers  = ["123456789012345678"]
state_file = "/var/lib/astar/discord-approvals.json"
```

The bot token is **not** set here: configure it on the
[settings page](#the-settings-page) (Discord card), via `DISCORD_BOT_TOKEN` in
the environment, or via `POST /secrets` with username `discord`.

See **[Discord bridge](discord.md)** for invite permissions, user tiers,
commands, mic timers, and server-mute behavior.

## `[echolink]` — EchoLink stations in the conference

Optional and **disabled unless present**. When configured, the node logs in to
the EchoLink directory at startup and admins can dial EchoLink stations into the
conference from the node page or via
[`POST /echolink`](control-api.md#post-echolink). Outbound only: incoming
EchoLink calls are ignored.

```toml
[echolink]
callsign = "KX7ABC-L"    # required; must end in -L (a link) or -R (a repeater)
servers  = ["servers.echolink.org", "naeast.echolink.org",
            "nasouth.echolink.org", "backup.echolink.org"]   # the default
location = "Anytown, ST" # shown beside the callsign in the directory
```

The password is **not** set here: it is stored under secret `echolink:<CALL>`
via `ASTAR_ECHOLINK_PASSWORD`, `credentials.toml`, or `POST /secrets`, and never
appears on the settings page.

**`[echolink]` refuses to load alongside `[discord]`, `[web] public_bind`, or
`[stream] enabled = true`**, both at startup and on settings-page saves, because
EchoLink's access policy prohibits linking to systems reachable directly from a
computer.

See **[EchoLink](echolink.md)** for key details, passwords, required ports, and
the full policy explanation.

## `[parrot]` — parrot tuning

Used only when the bridge is in parrot mode; ignored otherwise.

```toml
[parrot]
playback_delay_ms = 3000
silence_gap_ms    = 800
vox_threshold_db  = -40.0
```

In parrot mode, the node records each caller's transmission, plays it back to
that caller alone, and speaks a short signal report.

* `vox_threshold_db`: audio level in dBFS that counts as speech. Callers sending
  push-to-talk key signals are recorded while keyed instead.
* `silence_gap_ms`: duration of silence required to end the recording. Shorter
  pauses between words are kept in the recording.
* `playback_delay_ms`: delay between the end of the transmission and playback.

After the report, app callers and plain IAX2 clients are hung up. Linked
AllStarLink nodes stay connected so they can key up again until they unlink.

## Secrets

The `[secrets]` section declares the credential **source**, not the secret
values (except under `source = "config"`).

```toml
[secrets]
source = "file"     # "file" | "env" | "control" | "config"
```

=== "`file` (recommended)"

    All credentials (registration password, portal password, Discord bot token,
    per-node link secrets, per-peer inbound secrets) live in `credentials.toml`
    beside `node.toml`, or at the path in `[secrets] file` (relative paths
    resolve against `node.toml`'s directory, not the working directory). The
    [settings page](#the-settings-page) writes this file automatically.

    The settings page can relocate the file only to `node.toml`'s directory or
    the state directory (`$STATE_DIRECTORY`, or `state/` beside `node.toml`). It
    rejects paths containing `..`, non-existent directories, and any path or
    symlink resolving to `node.toml` itself. Paths edited directly in
    `node.toml` are unrestricted.

    ```toml
    # astar-server credentials — written by the settings page. Mode 0600.
    node = "…"            # registration password; mapped to [register].node_id at load
    portal = "…"          # allstarlink.org account password ([portal].user)
    discord = "…"         # bot token
    "link:2000" = "…"     # outbound dial secret for node 2000
    allstar-public = "…"  # bare username = inbound peer secret
    ```

    `node` is a fixed key rather than your node number so renumbering the node
    in the settings page does not orphan its password. Bare usernames store
    inbound peer secrets (supporting names like `allstar-public` that are not
    valid environment variable names). Under this source, the `[portal]`
    password comes from the `portal` key and `credential_env` is ignored.

    The file is created with mode `0600`, and **files readable by group or
    others are not loaded**. The node still starts (so a permissions error does
    not cause a crash loop under `--restart=always`) and logs:

    ```
    astar-server: credentials file /etc/iaxnode/credentials.toml is readable by group or others (mode 0o644); the node did not load it — run: chmod 600 /etc/iaxnode/credentials.toml
    ```

    Until the permissions are fixed, every credential on the settings page shows
    `not set`.

=== "`env`"

    Credentials are read from environment variables at startup:

    ```bash
    export ALLSTAR_NODE=<your node number>    # must match [register].node_id
    export ALLSTAR_SECRET=<your node password>
    export ALLSTAR_PEER_55553=<that peer's inbound secret>   # one per peer node
    export ALLSTAR_LINK_55553=<the secret we present dialing 55553>
    export DISCORD_BOT_TOKEN=<bot token>
    astar-server serve --config node.toml
    ```

    The portal password comes from the variable named in
    `[portal] credential_env`. Credentials saved on the settings page under this
    source apply until the next restart, except the portal password (which is
    read only at startup from the environment; move to `credentials.toml`
    first). The settings page provides **Move credentials to credentials.toml**,
    which copies all credentials visible to the running node (including the
    portal password) into the file and switches `source = "file"`.

=== "`control`"

    Nothing is read at startup; POST credentials to the loopback control port
    after the daemon starts:

    ```bash
    curl -X POST http://127.0.0.1:8730/secrets \
         -d '{"username":"<node>","secret":"<password>"}'
    ```

    The reply is `ok`; secrets cannot be read back. The settings page's
    credential rows use `POST /settings/credential` and offer the same migration
    to `credentials.toml`.

=== "`config`"

    Uses an inline `secret` key for single-file deployments where `node.toml`
    (for example `/etc/iaxnode/node.toml`) is mounted with restricted
    permissions. It covers the registration password only. **Repo-tracked
    templates keep this empty.**

    To migrate off this source from the settings page, save a credential and use
    **Move credentials to credentials.toml**, which imports the inline secret
    into `credentials.toml`, sets `source = "file"`, and clears `secret = ""` in
    that order so a crash between steps leaves authentication intact.

!!! danger "Never commit, paste, or screenshot a node secret"

    The daemon excludes credentials from `Debug` output, logs, snapshots,
    events, and error messages. Placing a password in a committed config file or
    bug report defeats those safeguards.

## The settings page

`http://127.0.0.1:8730/settings` edits every section on this page except
`[wireguard]` (shown read-only) and manages credentials in a browser. Access it
locally on the node or through an SSH tunnel:

```bash
ssh -N -L 8730:127.0.0.1:8730 <user>@<node-host>
```

Then open `http://localhost:8730/settings`.

**In-place editing.** Saves update `node.toml` in place while preserving
comments, key order, and unknown keys. Each section has its own card (Identity,
Listener, Audio & bridge, Announcements, Discord, Linking, M17, Hardware, Vocoders,
Advanced) with an independent **Save** button. Credentials use write-only
password inputs beside a `set` / `not set` chip; `GET /settings/state` reports
presence only and never echoes secret values.

**Live vs. restart fields.** Each field is tagged:

* `live` fields take effect immediately on save: bridge mode, mix-minus, local
  radio, parrot tuning, audio devices, M17 enable and `[m17.reflectors]`, packet
  log, and all credentials except the portal password.
* The portal password is read at startup. Under `source = "file"`, a saved value
  takes effect after the next restart and can then be checked with **Test the
  running credentials**. Under other sources, use **Move credentials to
  credentials.toml** first.
* `restart` fields are written to disk and take effect on restart: node number,
  registration, listener, announcements, DTMF, links, portal and Discord IDs,
  control bind, codec policy, M17 directory and Codec 2 directories, and trusted
  vocoders.

The header shows pending changes (`2 changes waiting for a restart`), and any
field whose running value differs displays the running value in gray underneath.
If a `live` field differs on disk due to a manual file edit, it shows a blue
`apply` tag with an Apply button instead of `restart`.

**Restart node.** The restart bar button re-executes the daemon in place with
the same arguments and PID, so `podman`, `systemd`, and `just node` see one
continuous process. It refuses while calls, links, or the Discord bridge are
active unless you confirm dropping them. A 30 s watchdog forces the restart if
teardown hangs. The page polls `/status` and reports `Back`, or reports after
one minute if the node did not return (a config error at startup exits non-zero;
check the log).

**The `file` badge.** The header's `file` badge turns red with the path when the
daemon cannot write to `node.toml`'s directory (required for atomic rename).
Grant write permission on that directory to the daemon user (in the published
container image, container UID 1000 mapped on the host).

**Templated `node.toml`.** If a provisioning tool (Ansible, Helm, etc.) renders
`node.toml` from a template, its next run overwrites settings-page edits and any
migration to `credentials.toml`. Either keep changes in your template or stop
templating the file.

**Conflict detection.** The page tracks the file state it loaded. If `node.toml`
changes on disk (via manual edit or deploy), the next save returns
`node.toml changed since the page loaded — reload to see the current file.`
instead of overwriting the change.

!!! danger "Confirmations for high-risk settings"

    Binding `[control]` to a non-loopback address or setting `auth = "off"` with
    no `allowed_nodes` both trigger a confirmation dialog stating the risk. A
    wildcard control bind (`0.0.0.0`, `::`) is rejected outright: it would
    expose an unauthenticated keying port on every interface while the port's
    `Host` check rejects LAN hostnames anyway.

## `[web]`, `[web.dns]` and `[stream]` — the public page

The public read-only listener page, built-in Let's Encrypt HTTPS, dynamic DNS,
and live audio streams are documented in [The public page](listening.md).
Sign-in settings (`anonymous_status`, `admin_on_public`, `rp_id`,
`session_idle_days`, `session_max_days`, `step_up_minutes`) are documented in
[Signing in](admin.md#settings).

## `[netrec]` — the net recordings pages

```toml
[netrec]
archive = "/var/lib/astar/netrec"    # the folder astar-netrec records into
```

When `[netrec]` is present, the node serves net recordings at `/nets/` from the
directory written by `astar-netrec`. Without it, `/nets/` returns 404. `archive`
matches `root` in `netrec.toml`. See [Net recordings](nets.md) for visibility
and deletion behavior.

## `[recording]` — recording every transmission

Optional; disabled by default. Saves every transmission carried by the
conference (including Discord audio) to disk. Defaults:

```toml
[recording]
enabled = false                      # true starts recording at the next start
dir = "/var/lib/astar/recordings"    # where the recordings go
max_bytes = "2 GB"                   # the most the folder may hold, at least 100 MB
max_age_days = 30                    # how long a recording is kept, 1–3650
frames = true                        # also keep the codec frames, for unamblify
```

When the directory exceeds `max_bytes` or a recording exceeds `max_age_days`,
the oldest recordings are deleted first. `max_bytes` accepts an integer with an
optional unit: `B`, `KB`, `MB`, and `GB` are base-1000 (`"2 GB"` =
2,000,000,000 bytes); `KiB`, `MiB`, and `GiB` are base-1024; a bare number is
bytes. All `[recording]` fields appear under **Recordings** on the settings page
and require a restart. See [Recording](recording.md) for file contents and
downloads.

## `[packet_log]` — a debug log of received packets

Debugging tool. With `debug_mode = true`, the Recordings page adds a **Capture
packets** button that writes received voice packets from live calls to a pcap
file for Wireshark until toggled off. Nothing is captured until you press the
button. Changes apply immediately on save without a restart, and saving stops
any capture in progress. See [Packet log](packet-log.md) for keys and admin
downloads.
