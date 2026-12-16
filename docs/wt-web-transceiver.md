# How the WT (Web-Transceiver) path works

**Audience:** anyone integrating or debugging the AllStar Web-Transceiver dial.
**Scope:** `Station::connect_wt` and everything it triggers, end to end.

## TL;DR

"WT" is the AllStar **Web-Transceiver** convenience path: a one-argument dial
(`connect_wt(node)`) that lets an authenticated AllStar account transmit through
its own node/repeater **on air**. It is a thin wrapper over the generic IAX2
`connect`, plus two AllStar-specific steps:

1. **Mint a portal token** over HTTPS from the AllStar web portal (using the
   account's *portal* credentials), and
2. carry that token in the IAX2 `CALLING_NAME` IE so the AllStar node recognizes
   the caller as the node owner and routes audio to the radio.

The IAX2 authentication itself still uses the ordinary guest secret
(`"allstar"`) — the portal password is **never** sent over IAX2 and never leaves
the token-minting HTTP step. This two-credential split is the single most
important thing to understand about WT.

## Two credentials, two jobs

| Credential | Where it's used | What it proves | Secret-free handling |
|---|---|---|---|
| **Portal account** (`user`, `password`, `node`) | HTTPS to `allstarlink.org` to mint a token — the auth API, or `/portal` as a fallback | "I own this account/node" | Resolved on demand; the password lives only inside `mint_wt_token` and is never stored in config/snapshot/event/log nor transmitted over IAX2 |
| **IAX2 guest secret** (`"allstar"`) | MD5 challenge/response in the IAX2 handshake | "I can complete the IAX2 auth" | Passed in-arg to the call; the same secret guest dials use |

The **on-air vs off-air** distinction is enforced entirely on the AllStar
server: a valid portal token in `CALLING_NAME` → the node treats you as the owner
and keys the repeater; a missing/invalid token → generic guest treatment
(typically an off-air monitor). The IAX2 secret is identical either way.

This is why WT and guest dials both use secret `"allstar"`; what makes a call
"WT / on-air" is the minted token, not the IAX2 secret.

## WT vs generic `connect`

Both paths funnel through the same `Station::connect(dest, calling, secret,
name)`. WT just pre-computes the arguments:

```
connect_wt("55553"):
  token  = mint_wt_token(portal_creds)        // HTTPS, blocking
  secret = config.secret                        // "allstar"
  connect(dest="55553", calling="55553", secret="allstar", name=token)
                                  └ calling_number      └ guest secret  └ CALLING_NAME = token
```

The path is then carried as `CallMode::WebTransceiver { node, name }`, which lowers
to a `CallProfile` that:
- sets `CALLING_NUMBER` = the node number (`"55553"`),
- sets `CALLING_NAME` = the minted token,
- **omits** the `CAPABILITY` IE (`send_capability = false`), and
- forces `CALLED_NUMBER = "s"` (the AllStar WT dialplan extension).

A generic `connect` instead sends the real caller-id as `USERNAME`, includes the
`CAPABILITY` codec mask, and dials the literal destination.

## The flow, stage by stage

### Stage 1 — Mint the portal token (`astar-asl3::mint_wt_token`)

Minting happens fresh for every connect and for the Settings **Test** button,
and there are **two** ways to do it:

* **Request 0, the API** — the endpoint AllStarLink's developer documentation
  publishes. One JSON POST, a token back, **no node involved**. This is what
  the engine tries first.
* **Requests 1 and 2, the scrape** — log in to the portal
  (`https://www.allstarlink.org/portal`) and read the token out of the Web
  Transceiver page's HTML. This is what the portal's own page
  does in a browser, and what DroidStar's `obtain_asl_wt_creds()` and the old
  `scripts/asl-wt-token.py` did before the Rust port. The engine now uses it
  **only as a fallback**, when the API gave nothing usable (unreachable, an
  unexpected status, a body it could not read, or no token at all) *and* a node
  is configured — the scrape cannot mint without one.

A login the API *refuses* is never retried against the scrape: wrong
credentials are wrong on both paths. The fallback exists for an endpoint that
moved or a portal that answered something the API grammar does not cover.

#### Request 0 — the API (`POST /api/v2/auth-wt-legacy`)

| | |
|---|---|
| Method / URL | `POST https://www.allstarlink.org/api/v2/auth-wt-legacy` — the portal's **origin**, not under `/portal` (documented at <https://allstarlink.github.io/developers/api/#webtransceiver>) |
| Header | `Content-Type: application/json` |
| Body | JSON, exactly two keys: `username` = the allstarlink.org account callsign, `password` = its **account** password. Built with `serde_json`, never string formatting — a password is arbitrary text and must be escaped by something that knows the grammar. |
| Node | **none.** The token is the account's, so nothing here needs a node the account owns. This is the whole reason the API path exists: an account saved without a node could not mint at all through the scrape. |
| Success | JSON `{"status":"OK","auth":1,"token":"<TOKEN>","msg":…}`. astar accepts the response when **`token` is a non-empty string**; `status` and `auth` are read for the error message only, never required to hold particular values. |
| Refused login | `HTTP 401` `{"status":"ERR","auth":0,"token":"","msg":"login failed"}` (probed live 2026-09-08) → `Asl3Error::Login`, and **no** fallback to the scrape. The status decides this **before** the body is parsed, so a refusal wrapped in HTML (an nginx page, a WAF challenge) is still a refusal and the password is not sent a second time. A 200-shaped refusal — `auth: 0` with a `msg` naming the login — is read the same way. |
| Malformed request | `HTTP 400` with `"msg":"Invalid JSON payload"` for a body that is not JSON, `"msg":"Invalid JSON fields"` for other field names (both probed live 2026-09-08). That is a bug in our own request, so the engine treats it like any other unusable answer: fall back to the scrape when a node is configured, `Asl3Error::Http` when there is none. |
| Authenticated but empty | a 2xx whose `token` is missing or empty is treated as "the API issued nothing": fall back to the scrape when a node is configured, `Asl3Error::NoToken` when there is none. Deliberately soft: the live success shape has not been observed yet, so if the token turns out to live under another key an account with a node still mints through the scrape instead of failing outright. Make it final, with no fallback, once a real success response has been seen. |
| Unreachable | transport failure, a non-JSON body, or another status (404 because the endpoint moved, a 5xx) → fall back to the scrape **if `creds.node` is non-empty**; otherwise `Asl3Error::Http`, whose message always names the path and the reason — `POST /api/v2/auth-wt-legacy: HTTP 404` or the transport error itself — so the failure is not mistaken for a portal problem |
| Timeout | 15 s |

#### Request 1 — log in *(fallback path)*

| | |
|---|---|
| Method / URL | `POST /portal/login.php` |
| Body | `application/x-www-form-urlencoded`: `user=<callsign>&pass=<portal password>` |
| What the portal expects | the **allstarlink.org account** callsign and its **account** password — not a node's IAX secret, not an ASL admin password |
| Redirects | **not followed** (`ureq` `max_redirects(0)`). The live portal answers a good login with a `302` to `/portal/`, and the cookies ride on that `302`. Following it would drop them. A direct `200` is accepted the same way. |
| Success signal | a `Set-Cookie` for **`PHPSESSID`**. No `PHPSESSID` → `Asl3Error::Login` ("portal login failed"). |
| Cookies kept | every `Set-Cookie` name=value pair the response carries, **except** ones the server is expiring (`Max-Age=0` or `expires=Thu, 01 Jan 1970`). Live login sets `PHPSESSID` **and** an `allstar_token` JWT, and expires a stale `allstar_become`. Forwarding only `PHPSESSID` renders the next page unauthenticated — the portal authenticates on the whole jar. |
| Timeout | 15 s per request |

#### Request 2 — fetch the transceiver page *(fallback path)*

| | |
|---|---|
| Method / URL | `GET /portal/webtransceiver.php?node=<node>` |
| Header | `Cookie: PHPSESSID=…; allstar_token=…` — the jar from request 1, `; `-joined |
| What the portal expects | a **node number the account owns** in `node`. With no `node` the page comes back with no token (checked live 2026-09-08; the Settings Test button read "rejected" for an account saved without one). Any owned node will do — the token is the account's, not the node's; the node is how the page decides you may have one. |
| Empty node | the engine sends **no** `node` parameter rather than `node=`, for configs that carry none; expect `TokenNotFound` from the live portal in that case |
| Success signal | the HTML contains `<param name="callingName" value="<TOKEN>"/>` (the applet parameter block of the page's embedded transceiver). A looser fallback scan for `callingName` followed by a quoted run of `[A-Za-z0-9_-]` covers markup drift. |
| Token shape | a short opaque string, e.g. `84906e5c0000`. Treat it as a per-session credential: it is not logged, not stored, not put in any snapshot or event. |
| Failure | no token in the page → `Asl3Error::TokenNotFound` ("no web-transceiver token in the portal response"). Causes, in the order to check: no node / a node the account does not own · a login that returned a cookie but is not actually authenticated (only `PHPSESSID` forwarded) · the portal changed its markup. |
| Transport | any connect/TLS/timeout failure → `Asl3Error::Http(<message>)` |

#### What the token is for

The token goes out **once**, as the IAX2 `CALLING_NAME` IE of the `NEW` frame
(`CallMode::WebTransceiver { node, name }` → `CallProfile.calling_name`), with
`CALLING_NUMBER` = the destination node and `CALLED_NUMBER` = `"s"`. The
AllStar node's dialplan hands `CALLING_NAME` to `authwebphone.pl`, which maps
the token back to the account's callsign and decides whether this caller keys
the radio. The IAX2 secret is still the guest `"allstar"`; the portal password
never leaves request 1.

#### Errors, as the layers see them

| Engine (`Asl3Error`) | Station (`StationError::Portal`) | App, a sign-in **Test** in Settings |
|---|---|---|
| `Login` | `portal/token error: portal login failed (no session cookie)` | "Wrong callsign or password" |
| `TokenNotFound` | `portal/token error: no web-transceiver token in the portal response (…)` | "Signed in, but AllStarLink gave no token" |
| `NoToken(msg)` | `portal/token error: AllStarLink answered but gave no usable token: <msg>` | same line as `TokenNotFound` |
| `Http(msg)` | `portal/token error: portal HTTP error: <msg>` | "Couldn't reach AllStarLink" |

A call that can't sign in shows one line for all four: "Couldn't sign in to
AllStarLink — check your AllStarLink account in Settings." The Test buttons
there run one sign-in each and say which error it was, through the
`IAX_SIGN_IN_*` codes of `iax_station_test_sign_in`.

The API path raises `Login` for a refusal (final, never retried against the
scrape). When there is no node to fall back with, it raises `NoToken` for a 2xx
without a token and `Http` for anything else it could not use; both messages name
`/api/v2/auth-wt-legacy` and the reason. AppAuth raises `NoToken` the same way.
From a sign-in, `TokenNotFound` comes only from the scrape; a station with no
credentials reports it too.

#### Checking it by hand

Two ways, both reading the password from the environment and never putting
it on a command line.

`scripts/asl-wt-check.sh` is the flow in plain `curl`, one request at a
time, and it says what the portal answered at each step. Step 1 is the API
call — the status and the JSON, token masked to its first four characters —
and the script stops there, exit 0, when a token comes back. Steps 2 and 3
are the fallback scrape, run for comparison when the API issued nothing:
the login status, the cookies set and kept, whether a token came back.
It mirrors the engine's own rules: a step-1 transport failure falls
through to the scrape when a node is set and exits 4 when there is none,
and after a 401 it says the engine stops there — the scrape steps still
run, but only for comparison, and the exit stays 2 whatever they return.
`--no-node` reproduces the unsaved-node case; `--show-token` prints whole
tokens. Exit status 2 means the login was refused (by the API, or by the
portal — after an API refusal the scrape's own result is informational),
3 a page with no token, 4 a transport failure with no node to fall back
with. Step 1 needs `python3` to build the JSON body; without it the
script says so and runs the scrape.
(`scripts/asl-wt-token.py` is the older Python original of the scrape
half, run with `uv`.)

```text
ASL_USER=<callsign> ASL_PASS='<portal password>' ASL_NODE=<owned node> scripts/asl-wt-check.sh
```

`live_mint` does the same thing through the engine's own code path and prints
the token or the category of failure, nothing else. The password goes in the environment,
never on a command line:

```text
ASL_USER=<callsign> ASL_PASS='<portal password>' ASL_NODE=<owned node> \
  cargo run -q -p astar-asl3 --example live_mint
```

`ASL_NODE` now only matters for the fallback: the API path mints without one.
The offline tests in `crates/astar-asl3/src/mint.rs` play both halves with a
`astar_http::testing` stub — the API's success/refusal/absent shapes, and the scrape's
`302`-with-cookies login and full-jar requirement — so the sequence above is
pinned without touching the live site.

### Stage 2 — Resolve the node to an address (`astar-asl3::resolve_node`)

The destination node number is resolved to `host:port`:
- **Primary:** a DNS **TXT** lookup of `<node>.nodes.allstarlink.org`, returning
  character-strings like `"NN=55553" "IP=104.232.32.242" "PT=4569"`; the `IP=`
  and `PT=` fields give the address (port defaults to 4569). The TXT query/parse
  is a hand-rolled RFC 1035 codec (`dns.rs`), trying the system resolver first,
  then `8.8.8.8` / `1.1.1.1`.
- **Fallback:** an `A`-record lookup of the same name on port 4569.

### Stage 3 — The IAX2 handshake

Driven by the pure outbound FSM in `astar-iax-core`. The WT-specific frame is the
**NEW**; the rest is standard IAX2 auth.

```
client                                   AllStar node
  │  NEW (CALLED="s", CALLING_NUMBER="55553",        │
  │       CALLING_NAME=<token>, USERNAME=            │
  │       "allstar-public", FORMAT=G.711µ,           │
  │       no CAPABILITY, CALLTOKEN=empty, dest=0)    │
  │ ───────────────────────────────────────────────▶│
  │                                                  │
  │  CALLTOKEN (anti-spoof token)                    │   (typical on ASL3)
  │ ◀───────────────────────────────────────────────│
  │  reset reliability seqno; NEW resent             │
  │  (same IEs + CALLTOKEN=<token bytes>, dest=0)    │
  │ ───────────────────────────────────────────────▶│
  │                                                  │
  │  AUTHREQ (MD5 challenge, real peer scallno)      │
  │ ◀───────────────────────────────────────────────│
  │  SetPeerCall(peer); AUTHREP(md5(challenge ||     │
  │  "allstar"))                                     │
  │ ───────────────────────────────────────────────▶│
  │                                                  │
  │  ACCEPT  ─────────────────────────────────────▶  │
  │ ◀───────────────────────────────────────────────│
  │  → Connected → CallStatus::Answered, audio opens │
```

Two subtleties that were hard-won bugs (don't regress them):

- **CALLTOKEN resent NEW keeps `dest_call = 0`** (ticket iax-ff7b). The
  CALLTOKEN frame's `source_call` is a throwaway anti-spoof scallno; Asterisk
  picks a *different* real scallno for the AUTHREQ. Putting the CALLTOKEN's
  scallno into the resent NEW's `dest_call` causes ASL3 to silently drop the
  call. The real peer scallno is learned later, from the AUTHREQ.
- **Reliability sequence reset on resend.** When the FSM moves NEW→resent, the
  reliability layer's `oseqno` is reset to 0 so the resent NEW starts a clean
  sequence (the WT shape work, iax-3fca).

The MD5 response is `md5(challenge || secret)` as lowercase hex, matching
Asterisk's `iax2_md5_hash`, with `secret = "allstar"` (the guest IAX2 secret —
again, **not** the portal password).

`Connected` fires on **ACCEPT** (IAX2 subclass 5); an ANSWER (Control subclass 4)
may or may not follow depending on the node's dialplan, and the FSM handles both.

### Stage 4 — Audio

A WT call rides `Manager::dial` + `Manager::route` and owns its own audio
channels (it shares no audio code with the inbound `Manager::adopt` path):

- **Output first:** `open_monitor_call` opens the playback device and joins it to
  a mixer bus before the call spawns, so RX audio has somewhere to go.
- **Mic after route:** `bind_mic` opens the capture device; the cpal callback
  feeds PCM into the `AudioRouter`, which resamples to 8 kHz and µ-law encodes
  160-byte frames, sending them to the call run-loop and waking it.
- **TX:** the run-loop drains mic frames → `SendVoice` → the first frame is a
  full Voice frame (G.711µ), subsequent ones are mini frames.
- **RX:** inbound Voice frames → `VoiceReceived` → decoded µ-law → the output bus
  mixer → cpal playback.

Ownership: `Station` → `Arc<Mutex<ConsoleSession>>` → `Manager` → `AudioRouter`
(owns the cpal streams). Each call has its own `CallAudio` channel pair.

## What the consumer sees

The whole thing is poll + snapshot, no callbacks:
- `connect_wt(node)` kicks off the handshake and returns. (It does block briefly
  on the portal HTTPS mint and the DNS resolve, which are synchronous.)
- The connection then progresses on the call's own thread; the consumer observes
  it via `snapshot().status` (`idle → dialing → answered`) and/or
  `next_event()` (`Answered`, `Hangup`, …).
- Once `answered`, `set_ptt(true/false)` keys/unkeys transmit; `tx_db`/`rx_db`/
  `remote_ptt` in the snapshot track levels.

## Configuration

Set the portal credentials on the station config; the guest secret defaults to
`"allstar"`:

- Rust: `StationConfig { portal: Some(PortalCredentials { user, password, node }), secret, .. }`
- C-ABI: `IaxConfig { portal_user, portal_pass, portal_node, secret }` —
  `portal_user` and `portal_pass` must be non-NULL to enable the WT path;
  `portal_node` may be NULL.
- Swift: `StationConfig.portalUser / .portalPass / .portalNode / .secret`
- Python: `Station(portal_user=…, portal_pass=…, portal_node=…, secret=…)`

The portal password is consumed into the config and used only at mint time; it is
never echoed into a snapshot, event, log, or any IAX2 frame.

## Code map

| Concern | Location |
|---|---|
| `Station::connect_wt` (entry) | `crates/astar-station/src/station.rs` (`connect_wt`) |
| `StationConfig` + `PortalCredentials` | `crates/astar-station/src/config.rs` |
| Portal token mint (HTTPS) | `crates/astar-asl3/src/mint.rs` (`mint_wt_token`, API; `mint_wt_token_legacy_at`, scrape fallback) |
| Node resolution (DNS TXT) | `crates/astar-asl3/src/resolve.rs` (`resolve_node`), `dns.rs` |
| WT call mode → CallProfile | `crates/astar-iax/src/call_mode.rs` (`CallMode::WebTransceiver`) |
| NEW frame IEs | `crates/astar-iax-core/src/session/builders.rs` (`build_new`) |
| CALLTOKEN / AUTHREQ / ACCEPT FSM | `crates/astar-iax-core/src/session/handlers_outbound.rs` |
| MD5 challenge response | `crates/astar-iax-core/src/session/auth.rs` (`md5_response`) |
| Dial + audio wiring | `crates/astar-iax/src/manager.rs`, `crates/astar-iax/src/runtime.rs` |
| C-ABI entry | `crates/astar-sys/src/ffi.rs` (`iax_station_connect_wt`) |
| Swift / Python wrappers | `bindings/astar-station/Sources/AstarStation/Station.swift` (`connectWT`), `bindings/python/astarstation.py` (`connect_wt`) |
| Integration test (NEW shape + md5) | `crates/astar-iax/tests/wt_loopback.rs` |

## Related

- AllStar is a *policy layer*; the IAX2 core is vendor-neutral and also works
  against plain Asterisk (see the `astar-asl3` crate boundary).
- Live-tested against ASL3 parrot 55553 after iax-3fca (WT shape) + iax-ff7b
  (CALLTOKEN `dest_call=0` fix).
