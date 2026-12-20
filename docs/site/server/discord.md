---
icon: lucide/radio-tower
---

# Discord bridge

A Discord voice channel can join this node's conference as a **listen-only**
member: the channel hears the net, and the net never hears the channel. The bot
also provides slash commands so channel members can link the node to an AllStar
node or M17 reflector, check link status, and use a shared channel mic without a
login on the node itself.

This feature requires the `discord` cargo feature (`--features discord`) and a
`[discord]` section in `node.toml`. Nodes without both are unaffected.

!!! danger "Listen-only is a property of the build, not a setting"

    Nothing on this page or in configuration can put Discord audio on the air.
    The conference member is registered **non-contributing**, so the mixer never
    reads audio from it. `[discord]` has no `arm`, `key`, `transmit`, or
    `contributes` key, and `deny_unknown_fields` makes any invented key a
    startup error. The slash-command rule engine targets an interface that
    cannot express a transmit link, host, or port; both AllStar and M17 dial
    verbs are receive-only by contract.

    The mic described below controls **who may speak in the Discord channel**
    only, establishing rules, timers, and an audit trail before any future
    transmit capability exists.

## Setting the bot up

**1. Create the application.** In the Discord Developer Portal, create an
application, add a Bot, and copy its token (the only secret required).

**2. Leave all privileged intents OFF.** Presence, Server Members, and Message
Content are not needed. The bot uses only voice state and interactions.

**3. Invite the bot** using this URL with your application's client ID:

```
https://discord.com/oauth2/authorize?client_id=<APP_ID>&scope=bot+applications.commands&permissions=7343104
```

`7343104` grants five permissions: **View Channel**, **Send Messages**,
**Connect**, **Speak**, and **Mute Members**.

| Permission | What stops working without it |
|---|---|
| View Channel, Connect, Speak | The bridge cannot join voice or play audio. |
| Send Messages | Status lines and the PTT panel fail. Audio still works, but disclosures and the audit trail do not post. |
| Mute Members | **The single-open-mic rule.** The bot posts that it lacks the permission and everyone stays unmuted, making the mic a label rather than an enforced lock. |

Re-authorizing a bot already in the server **updates its managed role in place**
without kicking and re-adding it (use this to upgrade a bot invited with the
older `permissions=3148800` before Mute Members was required).

**4. Collect approver user IDs.** In Discord, enable *Settings → Advanced →
Developer Mode*, right-click each approver, and choose *Copy User ID*. Add these
to `approvers`.

**5. Provide the bot token.** Open `http://127.0.0.1:8730/settings#discord` and
click **Set** beside the bot token. Under `[secrets] source = "file"` (the
default for new nodes), it saves to `credentials.toml`. Under other sources, it
applies until restart and the page offers **Move credentials to
credentials.toml**. You can also set `DISCORD_BOT_TOKEN` in the environment
(`source = "env"`) or POST it to the control port:

```bash
curl -X POST http://127.0.0.1:8730/secrets \
     -d '{"username":"discord","secret":"<bot token>"}'
```

**6. Configure `[discord]` in `node.toml`:**

```toml
[discord]
guild_id   = "123456789012345678"
channel_id = "123456789012345678"
join_at_start    = false
announce_on_join = true

approvers  = ["123456789012345678"]              # (1)!
state_file = "/var/lib/astar/discord-approvals.json"
mic_timeout_secs = 180                           # (2)!
mic_silence_secs = 5                             # (3)!
```

1.  Master switch for slash commands and mic enforcement. When empty or absent,
    no slash commands are registered, nobody is muted, and the bot stays offline
    unless joined to voice.
2.  Hard timeout on the open mic, in seconds. `0` disables it.
3.  Silence duration in seconds before releasing the mic. `0` disables it.

`deploy/node.toml.example` includes these keys with inline comments.

!!! warning "Removing `approvers` does not unregister slash commands"

    The node registers its slash commands on READY via a bulk overwrite. If you
    later remove `approvers` from `node.toml`, the node stops registering
    commands but does not clear existing ones. They remain in Discord's command
    picker and fail with **"The application did not respond"**.

    Remove them manually in Discord under **Server Settings → Integrations →**
    the bot, or remove and re-invite the app.

!!! info "What the bot reads"

    Because the bot requests **no privileged gateway intents**, Discord never
    sends it message content or message events.

    The only message data it reads is message **IDs**. To keep its PTT panel
    visible, at most once per minute (and only when redrawing the panel), it
    fetches the IDs of the newest 20 messages in the voice channel's text chat
    to check whether its panel is still among them. No content, author, or
    attachment is read, stored, or logged. This requires **Read Message
    History** (usually granted to `@everyone`); without it, the check is skipped
    (logged once) and the panel is not re-posted.

## The four tiers

From broadest to highest privilege:

| Tier | Source |
|---|---|
| **everyone** | Anyone who can see the channel. |
| **approved** | Granted via `/approve` or the admin page. Persisted in `state_file`. |
| **admin** | Every approver, plus anyone added via `/admin add` or the admin page. Persisted in `state_file`. |
| **approver** | The `approvers` list in `node.toml`. **Config, not state**: approvers cannot be revoked, banned, or demoted from Discord, and are read-only on the admin page. Edit them on the settings page (`/settings#discord`, restart required); removing one prompts a confirmation noting that slash commands remain registered in Discord until removed there. |

**Banned** is separate and overrides every tier except approver: banned users
cannot run `/register` and hold no tier.

Admins cannot act on other admins; only an approver or the admin page can. (An
admin can always release their *own* mic.)

## The commands

Every command is visible to all users (no `default_member_permissions` is set).
When a user lacks permission, the node replies ephemerally with the specific
rule that denied the command instead of hiding the command in Discord's UI.

| Command | Who may run it | What it does |
|---|---|---|
| `/status` | everyone | Shows current link, mic holder, and whether commands are enabled. For an M17 link, also shows the callsign presented to the reflector and the last station heard. |
| `/register callsign:<call>` | everyone not banned | Records your callsign and requests dial access from approvers with one line in the channel (repeating does not re-ping). Running it again replaces your callsign, with three limits: once approved, changes are announced in the channel (*"@you changed their callsign from AJ7HR to KC1ABC."*), changes are refused while your M17 link is active (*"Hang up your M17 link first."*), and callsigns already registered to another member are refused (*"AJ7HR is already registered to another member — ask an approver."*). |
| `/dial allstar node:<n>` | approved | Links the node to an AllStar node, **receive-only**. Refused if the bridge is not in the voice channel or if anything is already linked. |
| `/dial m17 reflector:<name> module:<letter>` | approved, with a registered callsign | Links the node to one module of an M17 reflector, **receive-only**, presenting your registered callsign (see [Monitoring an M17 reflector](#monitoring-an-m17-reflector)). Refused if M17 is disabled, the bridge is not in voice, or anything is already linked. |
| `/dial dstar` | approved | Returns *"D-Star isn't wired into this node's conference yet."* |
| `/hangup` | approved | Hangs up **every** link, including an active M17 monitor (see below). |
| `/mic` (or `/mic state:on`) | approved | Takes the mic. You must already be in the voice channel. |
| `/mic state:off` | current mic holder | Releases the mic. |
| `/approve` · `/revoke` | admin | Grants or removes approved status. Revoking a user also hangs up any M17 link they dialed, since the reflector sees their callsign. |
| `/ban` · `/unban` | admin | Prevents the user from running `/register` and strips their tier. Also hangs up any M17 link they dialed. |
| `/unmic` | admin | Forces the current mic holder off the mic. |
| `/bot state:on\|off` | admin | Toggles the master switch. |
| `/admin add` · `/admin remove` | **approver** | Adds or removes admins. |

Every action posts a plain audit line in the voice channel's text chat (for
example, *"@someone was approved by @someone-else"*) without pinging anyone. The
same lines are written to the node's own log prefixed with
`astar-server: discord:` and including user IDs, so the audit trail does not
rely on Discord message retention.

!!! warning ""Receive-only" applies to the link, not the conference"

    `/dial` connects in **monitor** mode, so nothing from this node or Discord
    is transmitted over the new link; the far end hears silence.

    However, dialing still occurs *on this node* (just like DTMF or
    `POST /link`), so two things reach other connected peers: the node plays its
    *"connecting to node N"* announcement to every **other** inbound conference
    member that is not itself a link (web-transceiver users, handsets, or
    inbound nodes), and the dialed node's received audio is mixed into the
    conference for those peers.

    If one of those peers is an RF node connected in transceive, **that node**
    may transmit the relayed audio. This node's own radio PTT is never touched
    by Discord commands; no slash command path reaches the keying call.

    An M17 dial behaves the same way: reflector audio is mixed into the
    conference, the node announces *"Monitoring M17 reflector …"* to peers,
    inbound nodes hear the reflector continuously, and outbound transceive links
    hear it whenever someone else on the conference talks. Linked RF nodes put
    that audio on the air (see
    [Monitoring an M17 reflector](#monitoring-an-m17-reflector)). Additionally,
    an M17 dial publishes the dialer's registered callsign on a third-party
    network: while connected, the reflector lists that callsign as a connected
    client on its dashboard (nothing is transmitted under it).

    Approve users for `/dial` with this in mind. (Spoken announcements require
    `[announce.tts]` or a matching audio sample; without one, no announcement
    plays. `[announce] enabled` is not checked on this path, and conference
    audio is unaffected.)

!!! warning "`/bot state:off` leaves safe controls active"

    The master switch blocks `/register`, `/dial`, and *taking* the mic, while
    keeping `/status`, `/hangup`, `/mic state:off`, and admin commands active so
    users can inspect status, hang up, release the mic, and re-enable the bot.
    Turning the switch off also releases any open mic.

## Monitoring an M17 reflector

`/dial m17 reflector:<name> module:<letter>` links the node to one module of an
M17 reflector as a **receive-only monitor**. Module audio plays in the Discord
voice channel and to every conference member receiving the mix. The node sends
only protocol control packets (connect, keepalive reply, disconnect). The sender
code cannot construct voice packets, and `/mic`, PTT, and `POST /key` cannot
reach it.

!!! warning "A dial puts the reflector on the air"

    Although the monitor never transmits voice to the reflector, received audio
    is relayed to every linked AllStar node and EchoLink station on this node,
    and linked RF nodes transmit it. Inbound nodes hear it continuously;
    outbound transceive links and EchoLink stations hear it while someone else
    on the conference talks. Dial only reflectors whose traffic you are
    authorized to rebroadcast, and follow your license's retransmission rules.

    The bot includes this warning in both your reply and the channel line, along
    with live counts of connected AllStar and EchoLink stations, for example:
    *"Right now that is 3 AllStar connections and 1 EchoLink station, and any of
    them with a radio will transmit what this reflector carries."*

Four prerequisites must be met:

* **Operator opt-in.** M17 is off until `node.toml` contains an `[m17]` section
  (see [Configuration](configuration.md)). Otherwise the bot replies: *"M17
  isn't enabled on this node — its operator can add an `[m17]` section."*
* **Known reflector.** Names resolve from `[m17.reflectors]` or the configured
  directory; Discord users cannot supply raw addresses. Unknown names return
  *"I don't know a reflector called M17-XYZ. The node's operator can add it
  under `[m17.reflectors]`."*, and invalid modules return, for example,
  *"M17-ABC has modules A–D."*
* **Codec 2 decoder.** astar's own Codec 2 is built into every astar-server,
  so this only happens when `node.toml` picks the reference
  (`[vocoder] m17 = "codec2"`) and no `libcodec2` can be found: *"this node
  has no Codec 2 decoder — its operator chose the Codec 2 reference
  ([vocoder] m17 = "codec2"), which needs libcodec2 installed or astar-server
  built with codec2-static; m17 = "astar" needs neither."*
* **Registered callsign.** Required as the identity presented to the reflector;
  otherwise: *"M17 needs your callsign — run `/register callsign:<yours>`
  first."*

Refusals from the node are prefixed with *"Couldn't dial: "*.

Example channel messages when `AJ7HR` dials module C of `M17-USA`:

| Moment | Where | Text |
|---|---|---|
| Dial requested | your reply | *"Dialling M17 M17-USA C as AJ7HR (receive-only)…"*, followed by the relay warning on its own line |
| Dial requested | channel | *"@you → M17 M17-USA C (receive-only, as AJ7HR)"*, followed by the same warning |
| Reflector accepts | channel | *"Connected to M17 M17-USA C."* |
| No answer within 30 s | channel | *"M17 M17-USA C did not answer."* |
| Link ends remotely/error | channel | *"The link to M17 M17-USA C has ended: reflector refused the link."* Other reasons: `reflector sent DISC`, `no reply for 30 s`, `could not resolve <host>: <error>`, `no Codec 2 decoder`, `conference gone`, or `monitor stopped`. |
| `/hangup` | channel | *"@you hung up M17 M17-USA C."* |

The callsign is included in the public dial line so the channel has a record of
the identity presented to the reflector (`/register` already associates your
user with it). `/status` also displays it alongside the last station heard while
the link is active.

Because the reflector sees *your* callsign, the node enforces ownership:
callsign changes are announced, changes are refused while your M17 link is
active, duplicate callsigns across users are refused, and `/revoke` or `/ban`
hangs up any M17 link you dialed. `/bot state:off` leaves active links up.

Current limitations:

* **No jitter or reorder buffer.** Packets play in arrival order, so poor
  network paths sound choppy.
* **Single talker at a time.** Overlapping streams are dropped while one stream
  is playing, and streams arriving faster than real time are rate-limited to
  real time. Both increment `dropped_packets` in `GET /status`.
* **No automatic reconnect.** Failed links are torn down and reported once;
  dial again to reconnect. A reflector that refused or dropped the node is not
  automatically re-sent your callsign.
* **Not persisted across restarts.** Restarting the node ends the monitor.
* **D-Star is not wired in yet.** `/dial dstar` returns a refusal.

## Getting approved

1. A user runs `/register callsign:<call>`. One line posts in the channel. The
   callsign is required (3–8 alphanumeric characters, with at least one letter
   and one digit) and is used as the reflector identity for M17 (and future
   D-Star) dials. It appears beside their name on the admin page.
2. An admin runs `/approve @them`, or an approver clicks **Approve** on the
   [admin page](#the-admin-page). Both emit the same audit line.

Approval grants permission to *take* the mic; it does not unmute the user
automatically.

## The mic

**Everyone who joins the bridged voice channel is server-muted**, approved or
not, and notified once in the channel how to unmute. At most one user holds the
mic at a time.

Two ways to take the mic:

* **`/mic`**, and `/mic state:off` to release it.
* **The PTT panel** posted in the voice channel's text chat, with **🎙 PTT** and
  **Status** buttons. The PTT button is a **toggle**, not push-to-hold, because
  Discord buttons only emit click events.

Two timers prevent a stuck toggle:

| Key | Default | Behavior |
|---|---|---|
| `mic_timeout_secs` | 180 | Hard timeout. Releases the mic after this many seconds regardless of activity. `0` disables it. |
| `mic_silence_secs` | 5 | Releases the mic after 5 seconds of silence. `0` disables it. |

Silence detection infers speaking state from **voice packet timing** because
Discord provides no "stopped speaking" event. The voice driver runs in a mode
that **never decrypts or decodes** incoming Discord audio: it only observes
whether a stream sent a packet in a 20 ms tick, so no Discord audio enters the
process.

The silence timer is independent of the hard timeout. Even if packet observation
stops, the hard timeout still releases the mic on schedule.

!!! warning "Server mute limitations"

    A Discord server mute is **guild-wide and sticky**, and this policy applies
    it to everyone who joins the bridged channel.

    * A user who is muted and leaves voice **remains** server-muted because
      Discord does not allow a bot to change the voice state of an offline voice
      member. The node lifts the mute the next time they join any voice channel
      while the node is running. A moderator can also right-click them →
      **Server Unmute**.
    * **Nothing is enforced while the node is down.** The current mic holder
      stays unmuted, and new joiners are not muted.
    * There is a brief window between joining voice and the mute taking effect.
    * If a moderator manually mutes the mic holder, the node yields rather than
      re-unmuting them.

    For these reasons, the bridge is listen-only, and any future transmit-capable
    bridge must gate audio **at the node** rather than relying on Discord mutes.

## `/hangup` hangs up everything

`/hangup` and the admin page's **Hang up** button drop the node's **entire link
roster**, not just the link Discord dialed. Links created via `POST /link` or
over-the-air DTMF are disconnected as well, along with any accepted M17 monitor
regardless of who started it (an M17 monitor still connecting is dropped only if
Discord dialed it and nothing else is linked).

Keep this in mind before approving users on a node shared with non-Discord
links. Scoping `/hangup` to Discord-initiated links only is an open backlog
item.

## The admin page

```
http://127.0.0.1:8730/discord/admin
```

Provides approve, revoke, ban, unban, admin add/remove, mic control, hangup, and
the master switch using the same rules and audit lines as slash commands. It
also displays current channel members, mic holder, active links, and the last
error.

!!! danger "Served on `[control] bind` — never bind publicly"

    This shares the control port that can key a transmitter. Reach it remotely
    over an SSH tunnel:

    ```bash
    ssh -N -L 8730:127.0.0.1:8730 <user>@<node-host>
    ```

    Then open `http://localhost:8730/discord/admin`. Every route on this port
    enforces a `Host` allowlist (`localhost`), so a node bound to `0.0.0.0` and
    accessed via its LAN address returns **403** on all routes.

## The state file

`state_file` persists admins, approved users, bans, pending requests, and the
list of users server-muted by this node. It contains no secrets (only user IDs
and last-seen display names).

* In a container, **mount a persistent volume** for it so restarts do not wipe
  approvals.
* The **parent directory must exist**. A missing parent directory causes a
  startup error rather than failing later on the first approval.
* **Unparseable files cause a startup error.** Treating a corrupt file as empty
  would also erase the record of who this node server-muted, leaving users
  guild-muted with no tracking.
* **Omitting `state_file`** runs in memory only. The node logs a startup warning
  because server mutes are guild-wide: without persistence, the list of users
  this node muted is lost on restart. When those users rejoin, the node sees
  existing mutes with no record of having set them, treats them as moderator
  mutes, and leaves them muted until a **moderator unmutes them manually**.

If a disk write fails at runtime, the action still applies in memory and the
reply reports *"couldn't write the state file — this won't survive a restart"*.
