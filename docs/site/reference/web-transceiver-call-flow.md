---
icon: lucide/network
---

# ASL3 Web Transceiver IAX2 protocol (end to end)

This page documents the **full call flow** an `astar-lib` client uses to place a
Web Transceiver (WT) call to an AllStarLink (ASL3) node, verified against the
public parrot/echo node **55553** (`104.232.32.242:4569`). It covers three
stages: **out-of-band portal authentication**, **IAX2 call setup**, and **media
and teardown**.

IAX2 mechanics follow [RFC 5456][rfc] except where noted. Stage 1 (Web
Transceiver authentication) is an AllStarLink-specific layer with **no RFC
basis**.

[rfc]: https://datatracker.ietf.org/doc/html/rfc5456

!!! abstract "Summary"

    1. **Portal-side (HTTPS, out of band):** log in to the AllStarLink portal
       with your callsign and portal password to mint a Web Transceiver
       **token**. That token becomes the IAX2 `CALLING_NAME`.
    2. **IAX2 setup:** `NEW` (empty CALLTOKEN) → `CALLTOKEN` → resent `NEW`
       (`dest_call = 0`, echoed CALLTOKEN, WT IEs) → `AUTHREQ` → `AUTHREP`
       `md5(challenge + "allstar")` → `ACCEPT` → `RINGING` → `ANSWER`.
    3. **Media:** the **first** post-answer voice frame must be a **full**
       Voice frame; subsequent frames are mini frames. Mini-only output triggers
       a VNAK storm and a hangup.

## Stage 1 — Web Transceiver authentication (out of band)

ASL3 gates Web Transceiver guests behind a portal-minted token. The IAX2
credentials themselves are the **shared guest** credentials
`allstar-public` / `allstar`. Per-user identity is carried in the `CALLING_NAME`
IE token and validated by the node's dialplan, **not** by the IAX2 AUTHREP.

!!! warning "Out-of-band and undocumented"

    Standard IAX softphones (such as iaxRpt) **cannot** pass this gate natively;
    it requires an active portal-side WT session. Dedicated WT clients
    (Transceive, DVSwitch Mobile, SharkRF) reverse-engineered this flow, and the
    sequence below replicates DroidStar's `obtain_asl_wt_creds`. Scraping the
    token from portal HTML is unofficial and fragile (markup can change; a
    `/api/v2/auth-wt-legacy` replacement is planned).

### Minting the token

| Step | Request | Result |
|---|---|---|
| 1. Portal login | `POST https://www.allstarlink.org/portal/login.php` form-encoded `user=<callsign>&pass=<portal account password>` | `PHPSESSID` + `allstar_token` session cookies |
| 2. Mint WT creds | `GET https://www.allstarlink.org/portal/webtransceiver.php?node=<a node you OWN>` (must be your own node; a dummy like `12345` returns "Node not found") | HTML page embedding an `<applet>` whose params **are** the credentials |

The `<applet>` parameters:

```text
user=allstar-public  pass=allstar  host=<node IAX ip:port>
callingNo=<node>     callingName=<TOKEN>     callSign=<callsign>
```

Extract the **`callingName`** value: that opaque hex string is the **token**. It
is **callsign-bound and works for any destination node** (in testing it was
minted via node 77777 and used to call 55553). The token is tied to the session;
mint a fresh token per connection.

!!! note "What `mint_wt_token` extracts"

    The `<applet>` parameter block above is historical reverse-engineering
    context. The current `mint_wt_token` implementation
    (`crates/astar-asl3/src/mint.rs`) extracts only **`callingName`** from the
    portal HTML. The remaining fields (`user`, `pass`, `host`, `callingNo`,
    `callSign`) are hard-coded or supplied by the caller rather than scraped.

!!! note "Do not test the token with a direct curl"

    A direct `GET .../authwebphone.pl?<token>` returns `???`. The token
    validates **only inside an inbound IAX2 call context**, not via a standalone
    HTTP request. Dial a node to test it.

### AppAuth (ASL002): the replacement token

AllStarLink's App Authentication standard (ASL002, released 2026-12-05)
replaces the Web Transceiver token, whose logins end on **2027-06-03**. astar
can use either or both, as its sign-in method setting says: the macOS app
defaults to the Web Transceiver token first and AppAuth when that fails,
`astar-server` to AppAuth first and the Web Transceiver token when that fails,
and either can be set to use one alone.

| Step | Request | Result |
|---|---|---|
| Request a token | `POST https://api.allstarlink.org/v1/appauth/request`, JSON `{"username": "<callsign>", "password": "<portal account password>", "client-id": "<UUIDv4>"}` | HTTP 200 `{"status": true, "auth-token": "<token>"}`; bad credentials are also HTTP 200, with `"status": false` and a null token; HTTP 429 when rate-limited |

The `client-id` is a UUID the installation generates once and keeps; it is
used only for rate limiting (one request a second per client id, at most three
live tokens per client id and username). Tokens are single use and expire after
24 hours, so astar requests one per call and never reuses it.

The IAX2 call is the Web Transceiver call unchanged, except that
`CALLING_NAME` is `<auth-token>/<CALLSIGN>`, the callsign upper-cased. The
node's dialplan splits it at the `/` and checks the token with
`/v1/appauth/validate`.

### The node-side gate (dialplan)

The guest call enters the node's `[allstar-public]` dialplan context, which
queries the auth helper with `CALLING_NAME` (the token):

```text
... CURL(https://.../authwebphone.pl?<CALLING_NAME>) -> RESP
  RESP == "OHYES<callsign>"  -> proceed (connect to the node, run Rpt())
  RESP == "???" (or not "OHYES...") -> Answer; Wait(1); Hangup   (cause 16)
```

`authwebphone.pl` resolves the token back to its bound callsign. A valid token
returns `OHYES<callsign>` and the call proceeds. Any other response runs
`Answer; Wait(1); Hangup`, so an unauthenticated call appears to answer and then
drops **~1 second later** with cause 16. That 1-second drop is the dialplan's
`Wait(1)`, not a protocol timeout.

!!! danger "Diagnosing the ~1 s post-answer hangup"

    A ~1 s post-answer hangup is **not** an IAX2, media, or keepalive failure:
    it is the dialplan rejecting `CALLING_NAME`. The `ANSWER` comes from the
    reject path, not `app_rpt`. With a valid token, the call plays "connected to
    node N" and stays up (confirmed: 26 s, 344 voice frames received, vs. the
    1 s drop).

## Stage 2 — IAX2 call setup

This stage follows standard IAX2 ([RFC 5456 §6, §8][rfc]), plus ASL3's
`dest_call=0` requirement on the resent `NEW` and the WT IE set.

```mermaid
sequenceDiagram
    participant C as astar-lib
    participant N as ASL3 node
    C->>N: NEW  (IE: CALLTOKEN = empty)
    N->>C: CALLTOKEN  (opaque token)
    C->>N: NEW  (dest_call=0, CALLTOKEN echoed, WT IEs)
    N->>C: AUTHREQ  (auth methods, CHALLENGE)
    C->>N: AUTHREP  (MD5 = md5(challenge + "allstar"))
    N->>C: ACCEPT  (format)
    N->>C: CONTROL RINGING
    N->>C: CONTROL ANSWER
```

### CALLTOKEN exchange

1. Send a `NEW` carrying **only an empty `CALLTOKEN` IE** (no other IEs are
   needed yet). This is the RFC 5456 §6.7 / §8.6.x anti-spoofing call-token
   challenge.
2. The peer replies with a `CALLTOKEN` frame containing an opaque token.
3. **Resend the `NEW`** echoing that token, now carrying the full WT IE set.

!!! danger "ASL3 rule: the resent NEW must carry `dest_call = 0`"

    A `NEW` must **always** have `dest_call = 0`, including the resent one after
    a `CALLTOKEN`. Do **not** set `dest_call` to the `source_call` of the
    `CALLTOKEN` frame (that `scallno` is a temporary anti-spoof value). ASL3
    **REJECTs** a `NEW` with a non-zero `dest_call`. The peer's real call number
    is learned later from `AUTHREQ` (in testing, `CALLTOKEN` came from `src=1`
    while `AUTHREQ` came from `src=6314`).

    This was confirmed on the wire in `astar-lib` (from a misreading of RFC 5456
    §8.6.1): changing the resent `NEW`'s `dest_call` from 0 to 1 reproduced the
    `REJECT`.

### The resent `NEW` IE set (Web Transceiver shape)

| IE | Value | Notes |
|---|---|---|
| `CALLTOKEN` | the token echoed from the peer's CALLTOKEN frame | RFC 5456 anti-spoof |
| `VERSION` | `2` | IAX2 protocol version |
| `CALLED_NUMBER` | `"s"` | the dialplan start extension, **not** the destination node |
| `CALLING_NUMBER` | `<destination node>` | the node being dialed (e.g. `55553`); the dialplan runs `Rpt(${CALLERID(num)})`, so this **must** be the target node, not your own |
| `CALLING_NAME` | `<token>` | the portal-minted WT token; the dialplan's auth gate |
| `USERNAME` | `allstar-public` | the shared WT guest user |
| `FORMAT` | `ulaw` | codec |
| `CAPABILITY` | **(omitted)** | the WT shape sends **no** CAPABILITY IE |

!!! note "Divergence from a standard IAX2 client"

    A standard IAX2 `NEW` sends `CALLED_NUMBER = <dialed number>` and a
    `CAPABILITY` IE advertising supported codecs. The WT shape sets
    `CALLED_NUMBER = "s"`, passes the destination node in `CALLING_NUMBER`
    (because the dialplan reads `CALLERID(num)`), and omits `CAPABILITY`. This
    is specific to the ASL3/`app_rpt` dialplan, not RFC 5456.

### Authentication

ASL3 replies with `AUTHREQ` carrying a challenge. Compute the response using
standard IAX2 MD5 authentication ([RFC 5456 §8.6.13][rfc]):

```text
AUTHREP md5 = MD5( challenge_string + "allstar" )
```

`"allstar"` is the shared guest secret paired with `allstar-public`. The
per-user AllStar **account** password is used only in Stage 1 (portal login /
token minting) and is **not** used in `AUTHREP`. On success, the node sends
`ACCEPT`, followed by `CONTROL RINGING` and `CONTROL ANSWER`.

!!! note "RINGING and ANSWER are not guaranteed"

    The FSM treats `ACCEPT` as the connection trigger and enters the active
    media state on `ACCEPT`. `CONTROL RINGING` and `CONTROL ANSWER` may or may
    not follow depending on the dialplan. Do not gate media on receiving both
    signals; `ACCEPT` is sufficient.

## Stage 3 — Media

Once answered, audio is carried in IAX2 Voice frames. Keying behavior is
documented in [app_rpt TEXT commands](app-rpt-text-commands.md): for a WT
caller, the node operates in `RADIO_KEY_NOT_ALLOWED` mode, so **voice frames key
the link**.

### First frame must be a full Voice frame

!!! danger "RFC 5456 §6.4 — establish context with a full Voice frame first"

    The **first** media frame after answer **must** be a **full Voice frame**
    (`FrameType::Voice`, codec in the subclass, full 32-bit timestamp).
    Subsequent frames may be **mini frames** carrying only the low 16 bits of
    the timestamp, inheriting the codec and high-16 timestamp bits from the last
    full frame. You must also resend a full Voice frame:

    - on a **codec change**, and
    - when the **high 16 bits of the 32-bit timestamp roll over** (~every 65 s).

    Sending **mini-only** output (without an establishing full frame) triggers a
    **VNAK storm** and a hangup. Wire-confirmed: a mini-only stream drew 65
    VNAKs and 0 echo frames, followed by `HANGUP` cause 16. Sending the first
    frame (and codec-change or timestamp-rollover frames) as full Voice frames
    and the rest as mini frames resolves this.

```mermaid
sequenceDiagram
    participant C as astar-lib
    participant N as ASL3 node
    Note over C: t = 0 (after ANSWER)
    C->>N: FULL Voice (codec=ulaw, ts=32-bit)
    C->>N: mini Voice (ts low-16)
    C->>N: mini Voice (ts low-16)
    Note over C: high-16 ts rolls (~65 s) OR codec change
    C->>N: FULL Voice (re-establish context)
    C->>N: mini Voice ...
```

### Keepalives

`chan_iax2` drives keepalives on its own schedule; the **peer does not need to
PING you**:

- `PING` roughly every **~21 s**
- `LAGRQ` roughly every **~10 s**

These are standard IAX2 reliability frames (RFC 5456 §8.4 `PING`/`PONG` and
`LAGRQ`/`LAGRP`). A WT client should answer them and does not need to initiate
them beyond its own reliability needs.

## Teardown — hangup cause

When the node tears down the call, it sends `HANGUP` with a **`CAUSE` IE**
(RFC 5456 §8.6.x cause codes). For example, `CAUSE = 16` is **Normal Clearing**
(the same code used by the `Answer; Wait(1); Hangup` reject path). Clients
should **surface this cause** rather than flattening it to a generic abort (for
example, "remote hung up (normal clearing)") so the operator can distinguish a
normal disconnect from a WT-gate rejection.

## Where ASL3 diverges from / layers on plain IAX2

| Aspect | Plain IAX2 (RFC 5456) | ASL3 / app_rpt |
|---|---|---|
| Auth identity | username + secret in AUTHREP | shared `allstar-public`/`allstar` AUTHREP **plus** an out-of-band portal **token** in `CALLING_NAME`, validated by the dialplan |
| `NEW` after CALLTOKEN | resend with the challenge echoed | **`dest_call` must stay 0** (ASL3 REJECTs non-zero) |
| `CALLED_NUMBER` / `CALLING_NUMBER` | dialed number / caller id | `CALLED_NUMBER="s"`, destination node passed in `CALLING_NUMBER` for `Rpt(${CALLERID(num)})` |
| `CAPABILITY` IE | advertised | **omitted** in the WT shape |
| Link keying | n/a | voice keys the link (`RADIO_KEY_NOT_ALLOWED`); see [TEXT commands](app-rpt-text-commands.md) |
| Link-layer signaling | n/a | `!NEWKEY1!` / `!NEWKEY!` / `!!DISCONNECT!!` / `L <list>` TEXT frames |
| Media context | full/mini Voice frames | same RFC rules, but ASL3 **enforces** the first-frame-full rule strictly (VNAK storm otherwise) |

## Confidence and provenance

- **Wire-confirmed against parrot 55553** (live captures, 2026-06-10): the
  `CALLTOKEN`→resent-`NEW`→`AUTHREQ`→`AUTHREP`→`ACCEPT`→`RINGING`→`ANSWER`
  sequence; the `dest_call=0` `REJECT` (reproduced by flipping 0→1); the
  first-frame-full / VNAK-storm behavior; the 1 s `Wait(1)` reject vs. the
  held-open valid-token call; `HANGUP` cause 16.
- **Reverse-engineered from app sources** (DroidStar `iax.cpp` /
  `obtain_asl_wt_creds`; `app_rpt` dialplan `[allstar-public]`): the portal
  login + token-mint flow and the `authwebphone.pl` `OHYES`/`???` gate.
- **Standard IAX2** ([RFC 5456][rfc]): frame types, MD5 auth, full/mini Voice
  frames, `PING`/`LAGRQ`, `CAUSE` IE.

The portal scrape is **unofficial and fragile**. The token-mint flow depends on
AllStarLink's portal markup and may break without notice.
