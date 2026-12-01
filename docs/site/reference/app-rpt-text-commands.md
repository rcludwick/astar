---
icon: lucide/message-square-code
---

# AllStar `app_rpt` IAX2 TEXT commands

Once an IAX2 call between two AllStarLink nodes is established, `app_rpt` runs
its own **link-layer protocol inside the call** over IAX2 TEXT frames.
[RFC 5456][rfc] defines the `TEXT` frame transport (full frame,
`frametype = AST_FRAME_TEXT`), while the **command vocabulary below
(`!NEWKEY1!`, `!NEWKEY!`, `!!DISCONNECT!!`, `L <linklist>`) is specific to
`app_rpt`** with no RFC basis.

[rfc]: https://datatracker.ietf.org/doc/html/rfc5456

All of these commands are sent as Asterisk `AST_FRAME_TEXT` frames. In IAX2, a
TEXT frame is a **full frame with `frametype = 7`** (`AST_FRAME_TEXT`), and the
command string is the NUL-terminated frame payload
(`datalen = strlen(txt) + 1`).[^textframe]

[^textframe]: The frame is constructed with
    `.frametype = AST_FRAME_TEXT` and `.datalen = strlen(txt) + 1` in
    `rpt_channel.c:439-444` (`send_usb_txt`), `:466-469` (`send_link_pl`),
    and `app_rpt.c:1892-1897` / `:3410-3415`. `AST_FRAME_TEXT` is frametype
    `7` in Asterisk's `frame.h` (`enum ast_frame_type`). The write goes through
    `ast_sendtext()` (`rpt_channel.c:490`, `:500`), which `chan_iax2`
    serializes as an IAX2 full TEXT frame per RFC 5456 §8.3.

## Command summary

| TEXT payload | Who sends it | When | IAX2 frame | Receiver behavior |
|---|---|---|---|---|
| `!NEWKEY1!` | The **answering** node (and the caller echoes it back) | Immediately after the call is answered, on a **node-to-node** link only | Full `AST_FRAME_TEXT` (frametype 7) | Sets `link_newkey = RADIO_KEY_NOT_ALLOWED` and clears `newkeytimer`. **VOICE frames key the link**; `AST_CONTROL_RADIO_KEY` control frames are ignored. |
| `!NEWKEY!` | A node selecting the **legacy redundant** keying mode | In response to a received `!NEWKEY!`, or to opt into redundant keying | Full `AST_FRAME_TEXT` (frametype 7) | Sets `link_newkey = RADIO_KEY_ALLOWED_REDUNDANT`, clears `newkeytimer`, and replies with `!NEWKEY!`. Keying uses periodic `RADIO_KEY`/`RADIO_UNKEY` control frames. |
| `!!DISCONNECT!!` | Either node tearing the link down gracefully | On disconnect | Full `AST_FRAME_TEXT` (frametype 7) | Marks the link disconnected (`RPT_LINK_DISCONNECT`) and forces retry exhaustion (`retries = max_retries + 1`) so the link is dropped. |
| `L <linklist>` | Every node, **periodically**, to each connected link | Every `linkpost_time` seconds (default **30 s**, range 10–40) | Full `AST_FRAME_TEXT` (frametype 7) | Stores the remainder after `"L "` as that link's `linklist` (the peer's connected-node topology). |

The string constants are defined in `apps/app_rpt/app_rpt.h:492-494`:

```c
#define DISCSTR    "!!DISCONNECT!!"
#define NEWKEYSTR  "!NEWKEY!"
#define NEWKEY1STR "!NEWKEY1!"
```

## Receiver dispatch: `handle_link_data`

Inbound TEXT frames on a link are dispatched in `handle_link_data`
(`app_rpt.c:1885`), called from the link-channel read loop at
`app_rpt.c:4708-4713`:

```c
// app_rpt.c:1901  — graceful disconnect
if (!strcmp(str, DISCSTR)) {
    mylink->disced  = RPT_LINK_DISCONNECT;
    mylink->retries = mylink->max_retries + 1;   // force the link down
    return;
}
// app_rpt.c:1906  — legacy redundant keying
if (!strcmp(str, NEWKEYSTR)) {
    if ((!mylink->link_newkey) || mylink->newkeytimer) {
        mylink->newkeytimer = 0;
        mylink->link_newkey = RADIO_KEY_ALLOWED_REDUNDANT;
        send_newkey_redundant(mylink->chan);     // reply with !NEWKEY!
    }
    return;
}
// app_rpt.c:1914  — modern node-to-node keying
if (!strcmp(str, NEWKEY1STR)) {
    mylink->newkeytimer = 0;
    mylink->link_newkey = RADIO_KEY_NOT_ALLOWED;
    return;
}
// app_rpt.c:1930  — periodic link-list update
if (*str == 'L') {
    if (strlen(str) < 3) return;
    ast_str_set(&mylink->linklist, 0, "%s", str + 2);  // drop the "L "
    return;
}
```

There is also an `!IAXKEY!` compatibility arm (`app_rpt.c:1922`) that is
silently ignored (an obsolete message formerly sent by iaxRpt).

## The TEXT senders

| Function | File:line | Emits |
|---|---|---|
| `send_newkey` | `rpt_channel.c:484-494` | `ast_sendtext(chan, NEWKEY1STR)` → `!NEWKEY1!` |
| `send_newkey_redundant` | `rpt_channel.c:496-504` | `ast_sendtext(chan, NEWKEYSTR)` → `!NEWKEY!` |
| `L <list>` sender | `app_rpt.c:3399-3420` | a `TEXT` frame `"L " + __mklinklist(...)` via `rpt_qwrite` |

```c
// rpt_channel.c:484
void send_newkey(struct ast_channel *chan)
{
    ast_channel_lock(chan);
    if (ast_sendtext(chan, NEWKEY1STR))            // "!NEWKEY1!"
        ast_log(LOG_WARNING, "Failed to send text %s ...", NEWKEY1STR);
    ast_channel_unlock(chan);
}
```

## The three keying modes (`link_newkey`)

Defined as an `enum` in `apps/app_rpt/app_rpt.h:498-502`:

```c
enum {
    RADIO_KEY_ALLOWED,            // = 0  AST_CONTROL_RADIO_KEY allowed
    RADIO_KEY_ALLOWED_REDUNDANT, // = 1  "!NEWKEY!"  — RADIO_KEY allowed, redundant
    RADIO_KEY_NOT_ALLOWED        // = 2  "!NEWKEY1!" — RADIO_KEY control frames ignored
};
```

These modes control **how the link determines whether it is keyed (PTT down /
receiving audio)** for half-duplex radio bridging.

### `RADIO_KEY_NOT_ALLOWED` (2) — the modern node-to-node mode

Current node-to-node IAX2 links use this mode. It is selected by the `!NEWKEY1!`
handshake, or set directly without a handshake for non-node peers.

- **VOICE frames key the link.** When a voice frame arrives and the link is not
  already keyed, `rxkey_helper` is called (`app_rpt.c:4621-4622`), setting
  `lastrealrx = 1`. After audio stops, the link unkeys once `rxlingertimer`
  (`RX_LINGER_TIME = 50` ms, `app_rpt.h:206`) elapses (unkey check at
  `app_rpt.c:3369-3371`).
- **`AST_CONTROL_RADIO_KEY` control frames are ignored.** The inbound
  control-frame handler checks that the mode is not `RADIO_KEY_NOT_ALLOWED`
  before honoring `RADIO_KEY` (`app_rpt.c:4750` and `:6407`):

    ```c
    // app_rpt.c:4750
    if ((f->subclass.integer == AST_CONTROL_RADIO_KEY) &&
        (l->link_newkey != RADIO_KEY_NOT_ALLOWED)) {
        rxkey_helper(myrpt, l);
    }
    ```

!!! warning "Practical consequence for an interoperable client"

    In `RADIO_KEY_NOT_ALLOWED` mode, sending an `AST_CONTROL_RADIO_KEY` control
    frame has **no effect** on the receiving node. Audio frames themselves key
    the link: to transmit to an `app_rpt` node, a client must send **voice
    frames** (the node does not relay or echo until it considers the link
    keyed). This was wire-confirmed against the parrot node: without audio
    frames, nothing is echoed.

### `RADIO_KEY_ALLOWED` (0) and `RADIO_KEY_ALLOWED_REDUNDANT` (1) — legacy

In these modes, keying is signaled **explicitly** with Asterisk control frames
rather than inferred from voice:

- `AST_CONTROL_RADIO_KEY` (control subclass **12**) → key up
- `AST_CONTROL_RADIO_UNKEY` (control subclass **13**) → key down

The subclass values 12 and 13 come from Asterisk's `enum ast_control_frame_type`;
`app_rpt` references them by name (for example, `app_rpt.c:3222`, `:3238`,
`:4569-4572`).

The **redundant** variant (mode 1, selected by `!NEWKEY!`) re-asserts the
current key state on a timer: every `REDUNDANT_TX_TIME = 2000` ms
(`app_rpt.h:98`), it resends `RADIO_KEY` or `RADIO_UNKEY` to match `lasttx`
(`app_rpt.c:3422-3430`) to guard against lost control frames:

```c
// app_rpt.c:3422
if (l->link_newkey == RADIO_KEY_ALLOWED_REDUNDANT) {
    if ((l->retxtimer += elap) >= REDUNDANT_TX_TIME) {
        l->retxtimer = 0;
        if (l->lasttx) ast_indicate(l->chan, AST_CONTROL_RADIO_KEY);
        else           ast_indicate(l->chan, AST_CONTROL_RADIO_UNKEY);
    }
}
```

## When the `!NEWKEY1!` handshake happens (and when it doesn't)

On call setup, the link starts in `RADIO_KEY_ALLOWED` and is **immediately
switched to `RADIO_KEY_NOT_ALLOWED` for ordinary node links**
(`app_rpt.c:7090-7094`):

```c
// app_rpt.c:7089
l->rxlingertimer = RX_LINGER_TIME;   // 50 ms
l->newkeytimer   = NEWKEYTIME;       // 2000 ms
l->link_newkey   = RADIO_KEY_ALLOWED;
if ((phone_mode == RPT_PHONE_MODE_NONE) && (l->name[0] != '0') &&
    !CHAN_TECH(chan, "echolink") && !CHAN_TECH(chan, "tlb")) {
    l->link_newkey = RADIO_KEY_NOT_ALLOWED;   // modern default
}
...
if (l->name[0] > '9') l->newkeytimer = 0;     // non-numeric peer: skip handshake
```

The **answering** node sends `!NEWKEY1!` only when the peer name is a numeric
node (`l->name[0] <= '9'`), meaning a node-to-node link (`app_rpt.c:7161-7163`),
and again from `answer_newkey_helper` (`app_rpt.c:6574-6582`). The **caller
echoes** `!NEWKEY1!` back on receipt (via `handle_link_data`, `app_rpt.c:1914`)
and on its own keyup path (`app_rpt.c:4731`).

!!! note "Web Transceiver callers skip the handshake"

    A Web Transceiver or phone caller presents a **non-numeric** name (a portal
    token or callsign, first character `> '9'`), so:

    - the node does **not** send `!NEWKEY1!` (gated on `l->name[0] <= '9'`,
      `app_rpt.c:7161`), and
    - `newkeytimer` is zeroed (`app_rpt.c:7096`), with the link already in
      `RADIO_KEY_NOT_ALLOWED`. Voice frames key the link from the start and no
      TEXT handshake is required. This matches what `astar-lib` observed: the
      parrot node never sent `!NEWKEY1!`.

### Handshake timeout (failure mode, not fatal)

`newkeytimer` starts at `NEWKEYTIME = 2000` ms (`app_rpt.h:88`). If a connected
node-to-node link never receives `!NEWKEY1!` and the timer expires while still
in `RADIO_KEY_NOT_ALLOWED`, `app_rpt` does **not** hang up; it logs a warning
and falls back to `RADIO_KEY_ALLOWED` (`app_rpt.c:3343-3356`), unkeying if the
link was keyed. If the link is not yet connected, it re-arms the timer for
another `NEWKEYTIME` (`app_rpt.c:3358-3363`).

## Periodic `L <linklist>` frames

Every `linkpost_time` seconds (default **30 s**, configurable from 10 to 40 in
`rpt_config.c:869`), each node sends each connected link a TEXT frame
`"L " + <link list>` describing its connected-node topology
(`app_rpt.c:3399-3420`). The receiver stores the string after `"L "` as that
link's `linklist` (`app_rpt.c:1930-1938`). These frames propagate mesh topology
and carry no keying or authentication semantics.

## Relationship to RFC 5456

- **Transport is standard IAX2.** TEXT frames are full frames with
  `frametype = AST_FRAME_TEXT` (7), reliably delivered and ACKed per
  [RFC 5456 §8.3][rfc]. An interoperable client only needs to send and receive
  IAX2 TEXT frames; payloads are opaque to IAX2.
- **The vocabulary is ASL3-specific.** `!NEWKEY1!`, `!NEWKEY!`,
  `!!DISCONNECT!!`, and `L <list>` are `app_rpt` application messages. RFC 5456
  does not define radio keying, link lists, or these strings.
- **`RADIO_KEY` and `RADIO_UNKEY` are Asterisk control frames**, carried as IAX2
  `CONTROL` frames (RFC 5456 §8.2). Subclasses 12 and 13 and their semantics are
  Asterisk/`app_rpt` extensions outside the RFC's enumerated control subclasses.

## Implementation status in `astar-lib`

Implemented in `handlers_outbound.rs`:

- **TEXT send**: `AppCommand::SendText` emits a reliable full TEXT frame via
  `build_text`; the payload is delivered to the peer as passed.
- **PTT keying**: `AppCommand::SendPtt(true/false)` emits `build_radio_key` or
  `build_radio_unkey`, sending the `RADIO_KEY`/`RADIO_UNKEY` control frames used
  in `RADIO_KEY_ALLOWED` and `RADIO_KEY_ALLOWED_REDUNDANT` modes.
- **Inbound `!NEWKEY1!`**: echoed back automatically without caller
  intervention.
- **Inbound `!!DISCONNECT!!`**: triggers a peer-initiated hangup (`Disconnected`
  event, `HangupOrigin::Peer`).
- **Inbound `RADIO_KEY` / `RADIO_UNKEY`**: surfaced to the application as
  `AppEvent::RemotePtt(true)` / `AppEvent::RemotePtt(false)`.
- **Other inbound TEXT**: surfaced as `AppEvent::TextReceived`; the application
  interprets command payloads such as `L <linklist>` and `!NEWKEY!`.

See [Web Transceiver call flow](web-transceiver-call-flow.md) for the media
rules specific to the WT guest path.
