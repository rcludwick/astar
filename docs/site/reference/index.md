---
icon: lucide/radio
---

# ASL3 / IAX2 protocol notes

These pages document the **AllStarLink (ASL3) IAX2 protocol** as
reverse-engineered for **astar-lib**, the Rust IAX2 client and protocol core
used by astar. They are intended as a reference for implementing interoperable
IAX2 endpoints that communicate with AllStarLink's [`app_rpt`][allstar] and as a
record of behavior observed against public AllStarLink infrastructure.

[allstar]: https://github.com/AllStarLink

The protocol is documented in two layers:

<div class="grid cards" markdown>

-   __[app_rpt IAX2 TEXT commands](app-rpt-text-commands.md)__

    The **link layer** `app_rpt` runs inside an established IAX2 call: the
    `AST_FRAME_TEXT` command vocabulary (`!NEWKEY1!`, `!NEWKEY!`,
    `!!DISCONNECT!!`, and periodic `L <linklist>` frames) and the three
    radio-keying modes (`RADIO_KEY_ALLOWED`, `RADIO_KEY_ALLOWED_REDUNDANT`, and
    `RADIO_KEY_NOT_ALLOWED`). Each claim is cited to the `app_rpt` C source.

-   __[Web Transceiver call flow](web-transceiver-call-flow.md)__

    The **end-to-end call**: how a Web Transceiver guest authenticates against
    the AllStarLink portal, the IAX2 `NEW` call shape ASL3 expects (CALLTOKEN,
    `dest_call=0`, and the WT IEs), media rules (first-frame-must-be-full
    Voice), keepalives, and hangup-cause handling.

</div>

## How the two layers fit together

```mermaid
sequenceDiagram
    participant C as astar-lib (caller)
    participant N as ASL3 node (app_rpt)
    Note over C,N: 1. IAX2 call setup (RFC 5456 + WT gate)
    C->>N: NEW (empty CALLTOKEN)
    N->>C: CALLTOKEN
    C->>N: NEW (dest_call=0, CALLTOKEN, WT IEs)
    N->>C: AUTHREQ (challenge)
    C->>N: AUTHREP md5(challenge + "allstar")
    N->>C: ACCEPT / RINGING / ANSWER
    Note over C,N: 2. app_rpt link layer (TEXT frames + keying)
    N-->>C: TEXT !NEWKEY1! (node-to-node only)
    C-->>N: TEXT !NEWKEY1!
    N-->>C: TEXT "L <linklist>" (periodic)
    Note over C,N: VOICE frames key the link in NOT_ALLOWED mode
    C->>N: full Voice frame, then mini frames
    N->>C: HANGUP (CAUSE IE, e.g. 16 = Normal Clearing)
```

The first phase is mostly standard IAX2 ([RFC 5456][rfc]), with ASL3 adding a
**Web Transceiver token gate** on top. The second phase (the TEXT handshake and
voice-keying) is specific to `app_rpt` and has no RFC basis. Both pages note
where ASL3 and `app_rpt` diverge from or extend standard IAX2.

[rfc]: https://datatracker.ietf.org/doc/html/rfc5456

## Scope and accuracy

!!! note "Sources and verification"

    These pages document behavior **observed against public AllStarLink
    infrastructure (the parrot/echo node 55553)** alongside an analysis of the
    `app_rpt` source code. Each protocol claim is traceable to one of three
    sources:

    - the cloned `app_rpt` C source, cited inline as `file:line`;
    - wire captures from live tests against node 55553;
    - [RFC 5456][rfc], the IAX2 specification.

    Where behavior is **inferred** rather than confirmed on the wire, the text
    notes it explicitly. Constants and line numbers reference the ASL3
    `app_rpt` tree (`apps/app_rpt.c`, `apps/app_rpt/rpt_channel.c`,
    `apps/app_rpt/app_rpt.h`).
