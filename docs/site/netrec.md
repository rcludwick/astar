---
icon: lucide/radio
---

# Net recorder

A **net** is a scheduled on-air meeting on a reflector (for example, every
Tuesday at 19:00) where operators take turns checking in.

`astar-netrec` is a standalone daemon for Linux and macOS that records
scheduled nets. Before each scheduled net, it connects to the reflector, records
the audio until the session window ends, and disconnects. For each session, it
creates a directory containing one continuous audio file for the full session,
one individual audio file per **over** (a single transmission from key-up to
unkey), and logs of talkers and events.

In addition to audio recording, `astar-netrec` can:

* Render each finished session as a 1080p MP4 video (`video.mp4`) suitable for
  uploading to YouTube (see [Video of each net](#video-of-each-net)).
* Stream public nets live to YouTube, Twitch, or both while recording (see
  [Going live on YouTube](#going-live-on-youtube)).

Both features require `ffmpeg`, which is installed separately.

## It never transmits

`astar-netrec` is **receive-only**. It has no microphone input, no audio output
device, and no push-to-talk (PTT) interface.

Because it shares the core engine with the rest of astar, the transmit code is
compiled into the binary. Three safeguards prevent transmission:

* **Receive-only wrapper.** The recorder only holds a listener handle with three
  operations: join a net, report link status, and leave. None of these can key a
  radio, and no other part of the recorder has direct access to the engine.
* **CI check.** `ci/guard-netrec-receive-only.sh` fails the build if recorder
  code references any keying call or bypasses the wrapper.
* **Output-only audio backend.** Audio flows only from the engine into the
  recorder. There is no capture input, and the D-Star transmit path refuses to
  run without one.

In practice:

* It never transmits audio on the reflector, including identification.
* It never opens a serial port for PTT.
* It runs without a radio, sound card, or USB radio interface attached.

The recorder does send a reflector login packet, because reflectors only send
audio to connected stations. It connects using your callsign plus a suffix
character (`<callsign> R` by default), so it appears separately from your own
station on the reflector dashboard (for example, `N0CALL R` alongside `N0CALL`).

Recordings are stored locally under the directory configured by `root`. Nothing
is uploaded or transmitted unless live streaming is explicitly enabled for a
public net.

## Networks it can record

This release supports two networks:

| `network =` | Reflector type |
|---|---|
| `"m17"` | M17 reflectors |
| `"dstar"` | D-Star reflectors using DExtra (XLX and compatible) |

Reflectors must be specified by address: `host`, `port`, and `module`. Lookup by
reflector name (`reflector = "M17-XYZ"`) is not yet implemented; the `reflector`
key is rejected on M17 nets and stored only as a metadata label on D-Star nets.

AllStarLink and EchoLink support is planned (see [What is coming](#what-is-coming)).
Nets with `network = "allstar"` or `"echolink"` are rejected with `"not yet
supported"`.

## Installing it

Build with the `release` feature set, which bundles the M17 codec and the
software D-Star vocoder:

```bash
cargo build --release -p astar-netrec --features release
```

This produces `target/release/astar-netrec`. Copy it to a directory on your
`PATH`, such as `/usr/local/bin/`. A build without `--features release` still
runs, and M17 uses astar's own Codec 2, which every build has; `check` and
`run` reject D-Star nets configured with `[vocoder] dstar = "software"`, and
`[vocoder] m17 = "codec2"` (the LGPL Codec 2 reference) then needs a system
`libcodec2`: `check` and `run` refuse an M17 net on it when none can be
opened.

### The first config

Generate a starter configuration file. If the path does not exist, `run` and
`check` write a commented template there and validate it:

```bash
astar-netrec --config ./netrec.toml check
```

Edit the file to set your callsign and at least one `[[net]]` entry, then run
`check` again. `check` validates the configuration, reports errors and warnings,
and lists the next ten scheduled sessions with join and leave times. It makes no
network connections.

### Running it as a service on Linux

[`astar-netrec.service`](netrec/astar-netrec.service) is a systemd unit. It runs
as the `astar` user, reads `/etc/astar/netrec.toml`, restricts write access to
`/var/lib/astar/netrec`, and restarts on failure after 30 seconds. The comments
at the top of the unit file list the same installation commands. Run these from
the directory containing the binary, the unit file, and your `netrec.toml`:

```bash
sudo install -m 0755 astar-netrec /usr/local/bin/
sudo useradd --system --home /var/lib/astar astar
sudo install -d -o astar -g astar /var/lib/astar/netrec
sudo install -d /etc/astar
sudo install -m 0644 netrec.toml /etc/astar/netrec.toml
sudo install -m 0644 astar-netrec.service /etc/systemd/system/
sudo systemctl enable --now astar-netrec
```

Skip the `useradd` line if the `astar` user already exists.

Place the config file before starting the service. The unit mounts `/etc`
read-only, so the service cannot generate a template file there. If the config
is missing, the service exits and systemd retries every 30 seconds until it is
present. Keep `root` set to `/var/lib/astar/netrec`, which is the only writable
directory permitted by the unit.

The 30-second restart delay prevents a startup refusal (see
[One recorder at a time](#one-recorder-at-a-time)) from hitting systemd's
restart rate limit.

### Running it as a service on a Mac

[`org.astar.netrec.plist`](netrec/org.astar.netrec.plist) is a launchd agent.
Copy it to `~/Library/LaunchAgents/`, replace `YOU` with your username
(launchd does not expand `~`), and load it:

```bash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.astar.netrec.plist
```

The agent starts at login, restarts on exit, and writes logs to
`~/Library/Logs/astar-netrec.log`. A sleeping Mac cannot record; see
[When the machine sleeps](#when-the-machine-sleeps).

### ffmpeg for a service

Video rendering and live streaming require `ffmpeg` (see
[Installing ffmpeg](#installing-ffmpeg)). On Linux, `apt install ffmpeg`
installs to `/usr/bin`, which is in the systemd unit's `PATH`. On macOS,
`astar-netrec` checks Homebrew directories automatically, so a launchd agent
finds `brew install ffmpeg` without extra configuration. If `ffmpeg` is
installed elsewhere, set `[video] ffmpeg` to its full path. Run `check` with the
service's config to verify which binary will be used.

### Keys for a service

If any net streams live, the service needs the [stream keys](#going-live-on-youtube).
There are two ways to provide them:

**`credentials.toml` next to the config** works for both systemd and launchd,
provided the file is owned by and readable only by the service user. For
systemd, place it at `/etc/astar/credentials.toml` owned by `astar`:

```bash
sudo install -m 0600 -o astar -g astar credentials.toml /etc/astar/credentials.toml
```

For launchd, place it next to the `netrec.toml` referenced in the plist, owned
by your user, with `chmod 600`.

**An environment file** is an alternative on Linux. systemd reads it as root
before starting the service, so the file can be owned by root and unreadable by
other users, including `astar`. The unit already references
`/etc/astar/netrec.env` as optional:

```bash
sudo install -m 0600 /dev/null /etc/astar/netrec.env
sudoedit /etc/astar/netrec.env
```

Add the keys (replacing the placeholders):

```text
ASTAR_NETREC_YOUTUBE_STREAM_KEY=abcd-efgh-ijkl-mnop-qrst
ASTAR_NETREC_TWITCH_STREAM_KEY=live_000000000_ExampleExampleExample
```

Then run `sudo systemctl restart astar-netrec`. Do not put stream keys in the
systemd unit file or launchd plist, as those files are world-readable.

## The commands

Every command accepts `--config <file>`, defaulting to `./netrec.toml`.

| Command | Description |
|---|---|
| `run` | Runs the recorder daemon: waits for each scheduled net, records it, and repeats. Used by the service. |
| `check` | Validates the config, reports the `ffmpeg` binary found (or why none was found) and which stream keys are configured (see [What `check` prints](#what-check-prints)), and lists the next ten scheduled sessions. Writes a template if the config file does not exist. |
| `now <NET> [--for 30m]` | Records the named net immediately (case-insensitive) for the specified duration, ignoring the schedule. Useful for testing a net configuration. Streams live if enabled for the net, but does not render `video.mp4` automatically (use `render` afterward). Serves the [recordings page](#the-recordings-page) while recording if `[web] local` is enabled. Press `Ctrl-C` to stop early and keep the recording. |
| `status` | Prints a one-line status for the recorder using the config's `root`: `recording "Tuesday M17 net" since 19:00, linked`, `waiting for "Tuesday M17 net", joining Tue 2026-11-10 18:55`, `idle, nothing scheduled`, or `not running`. Appends live stream status for each destination while streaming; see [Both at once](#both-at-once). |
| `render <SESSION>` | Renders (or re-renders) `video.mp4` for a finished session. `SESSION` is the session directory containing `session.json`. See [Rendering by hand](#rendering-by-hand). |
| `sstv <FILE> [--out <DIR>] [--codec <CODEC>] [--local <ADDR>]` | Decodes SSTV images from an audio file or packet capture into PNG files. Reads no config and makes no network connections. See [Decoding a recording by hand](#decoding-a-recording-by-hand). |

`status` and `now` require an existing config file; they do not generate a
template.

Logs are written to standard error and respect `RUST_LOG` (default: `info`).

### One recorder at a time

Only one recorder instance may run per `root` directory, because two instances
logging in with the same identity would disconnect each other from the
reflector. The first instance acquires an OS file lock on `root/.netrec.lock`; a
second instance exits with `"another recorder is running"`.

Because of this lock, `now` cannot run while the service is active. Stop the
service, run `now`, and restart the service when done.

The `.netrec.lock` file is never deleted. The lock is held by the running
process, not by the file's presence, and the OS releases it automatically when
the process exits or crashes. Keep `root` on a local filesystem; file locks may
not work reliably on NFS, SMB, or container bind mounts.

## The config file

`netrec.toml` has six section types: `[recorder]`, `[web]`, `[vocoder]`,
`[video]`, `[live]`, and one `[[net]]` table per net. `[video]` and `[live]` are
optional; see [Installing ffmpeg](#installing-ffmpeg) and
[Changing where streams go](#changing-where-streams-go). Unknown keys are
rejected as errors rather than ignored.

Default template:

```toml
[recorder]
root = "/var/lib/astar/netrec"
callsign = "N0CALL"
callsign_suffix = "R"
my_callsigns = ["N0CALL"]
max_bytes = "50 GB"
max_age_days = 365
pre_roll = "5m"
post_roll = "10m"

[web]
local = false
bind = "127.0.0.1:8050"

[vocoder]
dstar = "dongle"
trusted_serials = []

[[net]]
name = "Tuesday M17 net"
network = "m17"
host = "m17.example.org"
port = 17000
module = "C"
when = "Tue 19:00"
duration = "90m"
tz = "America/Denver"
visibility = "private"
my_side = false
```

### `[recorder]`

| Key | Default | Description |
|---|---|---|
| `root` | required | Archive root directory. Created automatically if missing. |
| `callsign` | required | Callsign used for reflector login. The placeholder `N0CALL` is accepted with a warning. |
| `callsign_suffix` | `"R"` | Single uppercase letter or digit appended to the callsign for login (producing `N0CALL R`). Other values, including spaces, are rejected so the recorder cannot collide with your bare callsign. |
| `my_callsigns` | `[]` | Callsigns treated as "my side" on the [recordings page](#the-recordings-page). Required if any net sets `my_side = true`. Copied into each session's `session.json` at start time so later edits do not affect past sessions. |
| `max_bytes` | `"50 GB"` | Maximum archive size. `KB`, `MB`, and `GB` use base 1000; `KiB`, `MiB`, and `GiB` use base 1024; a bare integer is bytes. Values below 500 MB produce a warning because sessions may be pruned shortly after recording. Enforced separately from free disk space; see [When the disk fills](#when-the-disk-fills). |
| `max_age_days` | `365` | Maximum retention age in days for finished sessions (1 to 3650). |
| `pre_roll` | `"5m"` | How long before the scheduled start to join the reflector (maximum 24 hours). |
| `post_roll` | `"10m"` | How long after the scheduled end to stay connected (maximum 24 hours). |

Durations are specified as number-and-unit sequences, such as `"90m"`,
`"1h30m"`, or `"45s"`.

Pre-roll and post-roll ensure early check-ins and late sign-offs are captured
when nets do not start or end exactly on schedule.

### `[[net]]`

| Key | Default | Description |
|---|---|---|
| `name` | required | Net name. Used for the net directory name, logs, and `status`. Matched case-insensitively by `now`. Cannot be empty, `.`, `..`, or contain `/` or `\`. |
| `network` | required | `"m17"` or `"dstar"`. |
| `host` | required | Reflector hostname or IP address. |
| `port` | 17000 (M17), 30001 (D-Star) | Reflector UDP port. |
| `module` | required | Reflector module letter (`A` to `Z`). |
| `reflector` | none | D-Star only: reflector name (such as `XLX458`), stored as a label in `session.json`. |
| `when` | required | Schedule expression; see [Saying when](#saying-when). |
| `duration` | required | Net duration, greater than 0 and at most 24 hours. |
| `tz` | required | IANA time zone for `when`, such as `America/Denver`. |
| `visibility` | `"private"` | `"private"` or `"public"`. Stored in `session.json`. On `astar-server`, public sessions are visible to everyone and private sessions require sign-in; see [Net recordings](server/nets.md). |
| `my_side` | `false` | Whether the session page enables the "My side" toggle by default. |
| `video` | `true` | Render `video.mp4` after each session. Requires `ffmpeg`; without it, audio recording still runs. See [Video of each net](#video-of-each-net). |
| `youtube_live` | `false` | Stream the net live to YouTube while recording. Requires `visibility = "public"`, a YouTube stream key, and `ffmpeg`. See [Going live on YouTube](#going-live-on-youtube). |
| `twitch_live` | `false` | Stream the net live to Twitch while recording. Requires `visibility = "public"`, a Twitch stream key, and `ffmpeg`. See [Going live on Twitch](#going-live-on-twitch). |
| `youtube_upload` | `false` | Parsed now and reserved for a future release; currently has no effect. Requires `visibility = "public"`. |

The configuration is rejected if two nets' recording windows overlap (including
pre-roll and post-roll), because a single recorder can connect to only one
reflector at a time. Overlap detection checks one year ahead, or further up to
ten years for one-off dates.

Net names must be unique and must not normalize to the same directory name (for
example, `Tuesday net` and `tuesday-net` conflict).

### `[web]`

```toml
[web]
local = true
bind = "127.0.0.1:8050"
```

When `local = true`, the recorder serves the [recordings page](#the-recordings-page)
on `bind` during both `run` and `now`. When `local = false` (the default), no
HTTP server is started. `check` rejects any `bind` address other than loopback
(`127.0.0.1` or `[::1]`) because the local page has no authentication and must
not be exposed on the network. If binding the port fails, the recorder logs an
error and continues recording.

### Saying when

`when` accepts four formats, interpreted in the net's `tz`:

| Format | Meaning |
|---|---|
| `"Tue 19:00"` | Every Tuesday at 19:00. |
| `"Mon Wed Fri 07:30"` | Every Monday, Wednesday, and Friday at 07:30. |
| `"daily 21:00"` | Every day at 21:00. |
| `"2026-11-14 18:00"` | One-time session on that date. |

Day names may be three-letter abbreviations or full names, in any case. Times
use 24-hour format.

Schedules follow local wall-clock time in `tz`, so UTC start times shift by one
hour across daylight saving time transitions:

* **Non-existent local time (spring forward).** If clocks skip from 02:00 to
  03:00, a net scheduled for `02:30` starts at 03:30 (shifted forward by the
  skipped hour).
* **Ambiguous local time (fall back).** If `01:30` occurs twice, the net starts
  at the first occurrence.

`check` displays each session's start time in the net's time zone with its zone
abbreviation so you can verify DST behavior.

## What a session looks like on disk

Under `root`, each net has a directory containing one subdirectory per session,
named after the local date and time the recorder joined:

```text
/var/lib/astar/netrec/
  .netrec.lock
  .netrec-state.json
  tuesday-m17-net/
    2026-11-10 1855/
      session.flac
      peaks.json
      overs/
        001 19-00-12 N0CALL.flac
        002 19-01-40 KD0XYZ.flac
      images/
        001 19-04-12 PD120 N0CALL.png
      log.jsonl
      log.csv
      checkins.txt
      session.json
      video.mp4
      .video.lock
```

| File | Contents |
|---|---|
| `session.flac` | Continuous mono FLAC recording of the entire session. Aligned to wall-clock time; silence is preserved so file offset maps to time of day. |
| `peaks.json` | 48 loudness samples per over, used by the recordings page to draw waveform bars. Written when the session closes. Sessions without `peaks.json` still render with flat bars. |
| `overs/NNN HH-MM-SS CALL.flac` | Individual FLAC file per over: sequence number, local start time, and the talker's **base call** (`unknown` if unreported). Suffixes are stripped (`KX0AAA E` and `KX0AAA-1` both map to `KX0AAA`). Includes roughly 1 second of trailing audio so endings are not clipped. |
| `images/NNN HH-MM-SS MODE CALL.png` | Decoded SSTV images: sequence number, local start time, SSTV mode, and talker's base call. See [SSTV pictures](#sstv-pictures). Created at session start and left empty if no images are received. If creation fails, an `error` row is logged, no images are saved for that session, and audio recording continues. |
| `log.jsonl` | Append-only JSON Lines event log with event kinds: `joined`, `over`, `image`, `dropped`, `rejoined`, `left`, `error`. Written incrementally so it survives crashes. |
| `log.csv` | Spreadsheet of overs with columns `start,end,duration_s,talker,file`. Written on session close, or rebuilt from `log.jsonl` after a crash. |
| `checkins.txt` | Unique base calls heard, one per line, in order of first appearance (`KX0AAA E` and `KX0AAA` count as one entry). Written and rebuilt like `log.csv`. |
| `session.json` | Session metadata: schema version (`format`, currently `1`), net, network, target, window start and end, `visibility`, `my_side`, `my_callsigns`, `sample_rate`, actual start and end times, end reason (`window`, `stopped`, `crashed`, or `error`), rejoin count, dropped frame count, and over count. |
| `video.mp4` | 1080p MP4 video rendered after session close; see [Video of each net](#video-of-each-net). Present only when `video = true` and `ffmpeg` is available. Written to `video.mp4.part` while rendering and renamed on completion. |
| `.video.lock` | Lock file preventing concurrent renders of the same session. Held via OS file lock and not deleted on exit. |

`root` also holds `.netrec-state.json` (read by `status`) and `.netrec.lock`
(described in [One recorder at a time](#one-recorder-at-a-time)).

Audio is saved at the engine's output rate (8000 Hz by default), recorded in
`session.json` as `sample_rate`. Each over's end time equals its start time plus
its duration, including the trailing tail of about 1 second.

If two sessions start within the same minute (for example, a `now` run right
after a scheduled session), the second directory gets a ` (2)` suffix instead of
overwriting the first.

### When a link drops

If the reflector connection drops mid-session, the recorder reconnects with
exponential backoff: 1 second after the first failure, doubling up to a maximum
of 30 seconds. The backoff resets to 1 second only after the connection stays up
for a full minute, preventing tight reconnect loops against a reflector that
disconnects immediately after login. `session.flac` stays aligned to wall-clock
time with silence during the outage, `log.jsonl` records `dropped` and
`rejoined` events, and `session.json` increments the rejoin count.

### When the machine sleeps

Recording stops if the machine goes to sleep:

* **Sleep past the window end.** On wake, the session closes immediately. The
  recording ends at the point the machine slept and does not rejoin late.
* **Sleep mid-window.** The recording is missing the duration of sleep, and
  `log.jsonl` records an `error` event noting the clock discrepancy.

On macOS, disable sleep while plugged in (via `caffeinate` or Energy settings).
Linux servers generally do not sleep unless configured to do so.

### When the disk fills

If the volume containing `root` has less than 500 MB free, the recorder refuses
to start new sessions and cleanly stops any active session, logging an `error`
event. Audio already recorded is preserved.

Video rendering requires an additional 2 GB of headroom (2.5 GB free total). If
less than 2.5 GB is free when a render is due, the render is skipped with a log
entry and the audio files are unaffected. You can render the video later with
[`astar-netrec render`](#rendering-by-hand) once space is available.

## The recordings page

To browse and play recordings locally, set `local = true` in `[web]`, restart
the recorder, and open `http://127.0.0.1:8050/nets/` on the same machine. `now`
also serves the page while it is actively recording and shuts it down when the
recording finishes. (On nodes running `astar-server`, the server provides the
same interface with authentication; see [Net recordings](server/nets.md).)

The local port has no authentication. It binds strictly to loopback so only
local processes can connect, and treats all local requests as an administrator:
private sessions are visible and finished sessions can be deleted. The server
validates the `Host` header on every request and returns HTTP 421 for any value
other than `127.0.0.1`, `localhost`, or `[::1]` with the bound port, preventing
DNS rebinding attacks.

### The list

The index page displays nets as cards. Each row inside a card represents one
session, showing the date and start time, duration, and unique check-in count.
Private sessions display a "Private" badge, and active sessions display
"Recording". Clicking a row opens the session page.

### One session

The session page renders the net as a message thread. Each over is a bubble
displaying the talker, duration, and waveform bars. Talker names show the
**base call** in regular text with any suffix (such as a D-Star module letter or
`-1`) in smaller text beside it, so `KX0AAA E` and `KX0AAA` group visually as
the same operator.

The top **play button** plays the session from the beginning, highlighting the
active bubble and scrolling to keep it in view. Click any bubble to start
playback from that over.

Audio streams from `session.flac` using HTTP range requests so seeking into the
middle of a long net does not require downloading the entire file. Safari has
known quirks when seeking in long FLAC files; report an issue if playback pauses
or seeks inaccurately there.

| Key | Action |
|---|---|
| Space | Play or pause. On a focused bubble, play from that over. |
| Left, Right arrow | Jump to the previous or next over. |
| Esc | Close the replay view. |

Keyboard shortcuts are disabled when focus is inside a text input or on a button
that handles the key.

### Short key-ups

Transmissions shorter than 1.5 seconds (such as a brief PTT check) render as
compact **chips** inline rather than full bubbles. Clicking a chip plays it like
a bubble.

### My side

The **My side** toggle aligns stations listed in `my_callsigns` to the right and
all other stations to the left. When disabled, all bubbles align to the left.
The browser remembers your toggle state; on first visit, it uses the net's
`my_side` setting.

The toggle is shown only when the session has callsigns to match: an M17 or
D-Star session with at least one entry in its `my_callsigns` (or in the local
config's `my_callsigns` on the local page). Otherwise, the toggle is hidden and
all bubbles appear on the left.

The list is read from the session's `session.json`, recorded when the session
started. For older sessions created before `my_callsigns` was saved to
`session.json`, the local page falls back to the current config's `my_callsigns`
(`astar-server` does not read `netrec.toml`, so older sessions show all bubbles
on the left there).

### The replay view

The **Replay** button opens a full-screen playback view showing the session
clock, play controls, and scrolling overs centered on the active transmission.
Press `Esc` to close it.

### Links to a moment

Append `#t=<seconds>` to a session URL (for example,
`http://127.0.0.1:8050/nets/.../#t=1260`) to open the page scrolled to the over
active at that offset. Append `&replay` (or use `#replay` alone) to open the
replay view immediately.

### Deleting a session

Administrators see a **Delete** button on finished sessions, which prompts for
confirmation before deleting the entire session directory. Active recordings
cannot be deleted. On the local page, all users have administrator access; on
`astar-server`, only administrator accounts see the button.

## SSTV pictures

SSTV (slow-scan television) transmits still images as audio tones, one scan line
at a time, over one to two minutes. Operators occasionally send SSTV images on
nets, and the ISS transmits them during ARISS events. `astar-netrec` decodes
received SSTV images automatically and saves them alongside the session audio.
(The macOS app supports the same decoding during calls; see
[SSTV pictures](macos/sstv.md) for decoder details.)

SSTV decoding is always active and requires no configuration. The recorder
cannot transmit and includes no SSTV encoder.

### Which nets can carry a picture

SSTV requires a network that carries uncompressed or waveform-coded audio. M17
and D-Star both use voice **vocoders** that model speech rather than arbitrary
waveforms, so SSTV tones do not survive those links. AllStarLink and EchoLink
carry SSTV reliably and will be supported once those networks are added (see
[What is coming](#what-is-coming)). In the meantime, you can decode SSTV from
external recordings with the [CLI command below](#decoding-a-recording-by-hand).

### What a picture leaves in the session

Decoding begins only after a valid **VIS header** (the tone sequence identifying
the SSTV **mode**, line count, resolution, and timing), preventing false
triggers from other tones. When an image completes:

* A PNG is saved to the session's `images/` directory, named by sequence number,
  local start time, mode, and talker base call (for example,
  `001 19-04-12 PD120 N0CALL.png`). Image sequence numbers are independent of
  over sequence numbers. Unidentified talkers are labeled `unknown`.
* An `image` event is appended to `log.jsonl`:

  ```json
  {"t":"2026-11-04T02:06:18Z","kind":"image","start":"2026-11-04T02:04:12Z","offset_ms":552000,"mode":"PD120","talker":"N0CALL","file":"001 19-04-12 PD120 N0CALL.png"}
  ```

  `t` is the log timestamp; `start` and `offset_ms` mark when the image began as
  wall-clock time and as an offset in `session.flac`. `log.csv` contains overs
  only and omits images.
* On the recordings page, the image appears in the conversation timeline at its
  start time as a bubble showing the mode, talker, and timestamp, aligned to
  that talker's side. Clicking the image opens it full-size in a new tab. As
  with over audio files, the web server only serves images listed in `log.jsonl`.

If transmission ends early or the link drops, 2 seconds of silence terminates
the decode. Images with at least 50% of their scan lines received are saved with
`"partial":true` in `log.jsonl` and an amber **partial** badge on the recordings
page. Images with fewer than 50% of their lines are discarded. Images still in
progress when the session closes follow the same rule.

If writing an image fails (for example, due to a full disk), an `error` event is
logged and audio recording continues.

### Decoding a recording by hand

`astar-netrec sstv` decodes SSTV images from an existing file:

```sh
astar-netrec sstv "tuesday-m17-net/2026-11-10 1855/session.flac"
astar-netrec sstv contact.wav --out ~/Pictures/sstv
```

Supported input formats (selected by file extension):

| Extension | Input format |
|---|---|
| `.wav` | 16-bit PCM at any sample rate. Uses the first (left) channel only. |
| `.flac` | Any sample rate and bit depth. Uses the first channel only. Compatible with `session.flac`. |
| `.pcap` | Packet capture of an AllStarLink call (from the macOS app or a [packet log](reference/packet-logs.md)). Voice packets are reordered by timestamp and decoded to audio first, handling out-of-order delivery and marking lost packets accurately. |

Decoded images are written as PNGs named `<stem>-<NNN>-<mode>.png` in the input
file's directory, or in `--out` (created if missing):

```text
saved ./contact-001-Martin1.png (Martin 1, 256 lines)
saved ./contact-002-Robot36.png (Robot 36, 240 lines)
```

Output paths include their directory prefix (`./` for the current directory, the
input file's directory, or the `--out` directory).

Existing files are never overwritten. If `contact-001-Martin1.png` already
exists, the command exits with an error; remove the existing file or specify a
different `--out` directory.

Two flags apply only to `.pcap` inputs:

* **`--codec <ulaw|alaw|slin|slin16|gsm>`**: specifies the call codec. Most IAX
  voice frames omit codec metadata; only periodic full frames include it. When
  omitted, the command reads the codec from the adjacent `.jitter.jsonl` file,
  or from the first full frame in the capture. If neither provides it, `--codec`
  is required. For `.pcap` files saved by the macOS app, the `codec` field is
  recorded in `pictures.jsonl`.
* **`--local <address:port>`**: specifies your local endpoint (for example,
  `192.0.2.20:4569`) so outbound packets are excluded. When omitted, it is read
  from the adjacent `.jitter.jsonl` file.

Truncated or partially damaged recordings (such as a FLAC file copied mid-write)
are decoded up to the point of corruption. Completed images before the damage
are saved, an image interrupted by the damage is saved as partial if at least
50% arrived, and a warning is printed for the unreadable remainder.

Exit codes:

| Code | Meaning |
|---|---|
| 0 | At least one image was saved. |
| 2 | Input was read successfully, but no images were found. |
| 1 | Error: unreadable input, unsupported format, missing `--codec`, corruption before any image was found, or output file already exists. |

## Video of each net

After a net ends, the recorder can render the session as `video.mp4` in the
session directory for upload to video platforms such as YouTube:

![A frame of a net video: the talker panel on the left with N0CALL talking, the conversation of overs on the right](images/netrec-frame-a.png)

The layout mirrors the [recordings page](#the-recordings-page):

* **Top bar**: network, reflector and module, net name, and local time of day.
* **Left talker panel**: a level-reactive disc for the active talker with their
  callsign and current over duration. Between overs, it displays the last active
  talker. The outer ring shows overall session progress.
* **Right conversation panel**: scrolling bubbles for each over showing talker,
  start time, duration, and loudness bars. The active bubble is highlighted.
  When `my_side = true`, callsigns in `my_callsigns` align to the right,
  matching the [My side](#my-side) view.
* **Bottom bar**: current video timestamp, total duration, and cumulative
  check-in count.

Audio is taken from `session.flac`, so the video length matches the full
recording including pre-roll and post-roll.

Output format matches YouTube's recommendations: 1920 × 1080 at 30 fps, H.264
video, 48 kHz stereo AAC audio, with `faststart` metadata at the beginning of
the file for immediate streaming playback.

### Turning it on

Video rendering is enabled by default (`video = true` on every `[[net]]`) once
`ffmpeg` is installed (see [Installing ffmpeg](#installing-ffmpeg)). Set
`video = false` on a `[[net]]` to disable it for that net. If `ffmpeg` is not
found at startup, the recorder logs one warning (`"no videos or live streams
will be made"`) and records audio normally.

### When it is drawn

Videos render automatically after a session closes at the end of its scheduled
window. Automatic rendering is skipped for sessions stopped early, sessions that
ended in an error, and sessions recorded with `now`. Any of these can still be
rendered manually.

Rendering runs on a dedicated background thread, processing one session at a
time in completion order so active recordings are not blocked. To reserve CPU
headroom for recording, `ffmpeg` is limited to two CPU cores. Rendering runs
faster than real time (especially during silent periods), though long nets
still take several minutes.

Output is written to `video.mp4.part` and atomically renamed to `video.mp4` on
completion. If the recorder stops mid-render, the `.part` file is deleted; any
`.part` file left after a crash is removed on the next startup. Interrupted
renders are not automatically requeued; run `render` manually instead.

Rendering requires at least 2.5 GB of free disk space (see
[When the disk fills](#when-the-disk-fills)).

### Rendering by hand

Use `astar-netrec render` to render or re-render a session's video:

```bash
astar-netrec --config /etc/astar/netrec.toml render "/var/lib/astar/netrec/tuesday-m17-net/2026-11-10 1855"
```

On completion, it prints a summary line:

```text
wrote /var/lib/astar/netrec/tuesday-m17-net/2026-11-10 1855/video.mp4 (162000 frames, 41210 reused, 5400.0 s)
```

`reused` counts frames identical to the previous frame, which `ffmpeg` encodes
cheaply; quiet nets have a high reuse count.

`render` reads only `[video] ffmpeg` and `[recorder] my_callsigns` from the
config file, so it works even if other config sections would fail `check`. It
can run alongside an active `run` daemon. It refuses to render a session that is
still recording or already being rendered by another process. Pressing `Ctrl-C`
aborts cleanly and removes `video.mp4.part`. An existing `video.mp4` is replaced
only after the new file finishes.

### Watching it

The recordings page serves the video at `<session-url>/video.mp4` (for example,
`http://127.0.0.1:8050/nets/tuesday-m17-net/2026-11-10%201855/video.mp4`), using
the same access rules as the session (private videos require sign-in on
`astar-server`) with HTTP range support for seeking. When `video.mp4` exists,
the session page displays a **Video** button next to Replay that opens the file
in a new tab.

## Installing ffmpeg

`ffmpeg` encodes the rendered frames and audio into H.264 and AAC. astar does
not bundle it; install your system package with `libx264` support.

On Debian or Ubuntu:

```bash
sudo apt install ffmpeg
```

Debian 13 ships `ffmpeg` 7.1 with `libx264`. On macOS with Homebrew:

```bash
brew install ffmpeg
```

The recorder searches for `ffmpeg` on `PATH`, then in `/opt/homebrew/bin`,
`/usr/local/bin`, and `/usr/bin`. Checking those fallback directories allows
macOS launchd agents (which run with a minimal `PATH`) to find Homebrew's
`ffmpeg`. To use a binary at another location, set `[video] ffmpeg`:

```toml
[video]
ffmpeg = "/opt/ffmpeg/bin/ffmpeg"
```

The value must be either a bare executable name (searched as above) or an
absolute path. Relative paths such as `bin/ffmpeg` are rejected.

### What `check` prints

`check` probes the configured `ffmpeg` binary for its version and available
encoders, printing the result before the schedule list:

```text
ffmpeg: /usr/bin/ffmpeg 7.1.1
live: YouTube key set, Twitch key missing
```

If `ffmpeg` is missing or lacks `libx264`, the first line explains the issue
(for example, `ffmpeg: ffmpeg was not found at ffmpeg: install it (...)`). A
missing `ffmpeg` does not cause `check` to fail, because audio recording does
not require it. The second line reports [live streaming](#going-live-on-youtube)
key presence without ever printing key values.

## Going live on YouTube

Live streaming broadcasts the rendered video frame and session audio to YouTube
in real time (with standard streaming latency) so listeners can follow along
without a radio.

Live streaming is restricted to **public** nets. Both `check` and the recorder
at session start reject live streaming on any net with `visibility = "private"`.

### On YouTube's side

YouTube requires live streaming to be enabled on your channel and uses a
**stream key** (a secret token identifying your channel; anyone with the key can
broadcast to it).

1. **Enable live streaming.** First-time activation requires channel
   verification and can take up to 24 hours.
2. **Create a reusable stream key.** In YouTube Studio, go to **Create →
   Go live**, then **Stream**. Under **Stream settings**, create a **reusable**
   stream key so the same key works across sessions, and copy it.
3. **Enable Auto-start and Auto-stop.** In the same settings, turn on
   **Auto-start** and **Auto-stop** so YouTube starts the broadcast when video
   arrives and ends it when the stream stops, without manual intervention in
   Studio.
4. **Set default visibility.** Choose public, unlisted, or private in Studio;
   each broadcast inherits that setting.

### On the recorder's side

Create `credentials.toml` next to `netrec.toml` and restrict its permissions to
the owner:

```toml
youtube_stream_key = "abcd-efgh-ijkl-mnop-qrst"
```

```bash
chmod 600 credentials.toml
```

Replace the placeholder value with your key from YouTube Studio. The recorder
refuses to read `credentials.toml` if group or other permissions are set: `run`
and `now` log the reason and record without streaming, and `check` fails with
the `chmod` command to fix it. Alternatively, set the
`ASTAR_NETREC_YOUTUBE_STREAM_KEY` environment variable, which takes precedence
over `credentials.toml`. See [Keys for a service](#keys-for-a-service) for
service deployments.

Enable live streaming on a public net:

```toml
[[net]]
name = "Tuesday M17 net"
# ...
visibility = "public"
youtube_live = true
```

Run `check` and confirm it prints `live: YouTube key set`. A net with
`youtube_live = true` and no configured key produces a warning and records
without streaming.

### What viewers see

The stream starts when the recorder joins the reflector (at the beginning of
pre-roll). Before the first transmission, the talker panel displays `"waiting
for the first over"` and the top corner shows a red **LIVE** badge. Once traffic
begins, the layout matches `video.mp4`, except that the outer progress ring
stays empty between overs because the total session duration is unknown in
advance.

The stream ends when the recorder leaves at the end of post-roll. With
Auto-stop enabled, YouTube ends the broadcast and archives it according to your
channel settings.

Two behaviors to expect in YouTube Studio:

* **Missing stream metadata warning.** The recorder sends video and audio
  streams without an initial FLV metadata packet. YouTube derives the stream
  parameters directly from the media, so this warning is benign.
* **No SSTV images in video.** SSTV images received during the net are saved and
  shown on the recordings page, but are not yet rendered into the live stream or
  `video.mp4`.

## Going live on Twitch

Twitch uses the same mechanism with its own key. In Twitch's **Creator
Dashboard**, open **Settings → Stream** and copy the **Primary Stream key**. Add
it to `credentials.toml` (or set `ASTAR_NETREC_TWITCH_STREAM_KEY`):

```toml
twitch_stream_key = "live_000000000_ExampleExampleExample"
```

Enable it on a public net:

```toml
twitch_live = true
```

Twitch's ingest requirements determine the encoder profile used for both
platforms: a constant 4500 kbps video bitrate and a **keyframe** every 2
seconds.

## Both at once

When both `youtube_live` and `twitch_live` are enabled, the recorder renders and
encodes the stream **once** and fans out the encoded output to both destinations.
Each destination maintains an independent connection:

* If one destination drops, the other continues uninterrupted. The dropped
  destination reconnects with exponential backoff (1 s, 2 s, 4 s, up to 30 s). The
  backoff resets to 1 second after a connection stays up for 1 minute.
* If a destination cannot keep up with the bitrate, it skips forward to the next
  keyframe instead of accumulating latency.

`status` appends live stream state to its output line:

```text
recording "Tuesday M17 net" since 18:55, linked · live 1080p30: YouTube live, Twitch retrying
```

Each destination reports `connecting`, `live`, `retrying`, or `off`. `1080p30`
indicates the active output profile.

### When the machine cannot keep up

If real-time encoding falls more than 2 seconds behind the audio, the recorder
jumps the stream forward to 0.5 seconds behind to bound latency. If this jump
occurs three times within one minute, the recorder restarts the encoder one
step down on the quality ladder:

| Step | Resolution and frame rate | Video bitrate |
|---|---|---|
| 1 | 1080p, 30 fps | 4500 kbps |
| 2 | 1080p, 15 fps | 4500 kbps |
| 3 | 720p, 15 fps | 2500 kbps |

Frame rate drops before resolution because the video layout changes slowly and
15 fps remains smooth. The encoder does not step back up within a session; the
next session starts at step 1 again. Encoder restarts keep the RTMP connections
open so YouTube and Twitch streams stay continuous. If `ffmpeg` exits
unexpectedly, it restarts with exponential backoff (1 s, 2 s, up to 30 s) and
resumes streaming.

Audio recording is decoupled from live streaming. The streamer consumes a copy
of the audio stream, so encoder stalls or drops never affect the saved
recording.

## Keeping the keys secret

A stream key grants publish access to your channel. The recorder enforces four
protections:

* **Separate from `netrec.toml`.** Keys are stored only in `credentials.toml`
  (restricted to owner-only permissions) or in environment variables, so
  `netrec.toml` can be shared or backed up safely.
* **Never logged or persisted in state.** Keys are omitted from logs, error
  messages, `session.json`, and `.netrec-state.json`. `check` prints only
  `"set"` or `"missing"`.
* **Never passed to `ffmpeg`.** Process command lines are visible to all local
  users (for example via `ps`), so `ffmpeg` only encodes media while
  `astar-netrec` handles the RTMPS connections and authentication directly. The
  recorder also strips all `ASTAR_NETREC_*` variables from the environment
  before spawning `ffmpeg`.
* **Encrypted in transit.** Stream keys are sent in the RTMP URL at connection
  setup. The recorder connects only over **RTMPS** (RTMP over TLS) with server
  certificate verification.

### Changing where streams go

The `[live]` section configures ingest URLs (without stream keys). Defaults
point to YouTube and Twitch:

```toml
[live]
youtube_ingest = "rtmps://a.rtmps.youtube.com/live2"
twitch_ingest = "rtmps://ingest.global-contribute.live-video.net/app"
```

You can override either URL with another `rtmps://` endpoint (such as a regional
Twitch ingest server). Plain `rtmp://` is permitted only for loopback addresses
(`127.0.0.1`, `localhost`, or `[::1]`) for local testing. `check` rejects URLs
containing extra path segments after the application name (such as an
accidentally appended stream key) without echoing the rejected suffix.

## Retention

The recorder enforces archive limits automatically and is the only component
that deletes sessions:

1. Finished sessions older than `max_age_days` (measured from session end) are
   deleted.
2. If total archive size still exceeds `max_bytes`, the oldest finished sessions
   are deleted until usage is within the limit.

Retention runs at startup, after each session closes, and hourly while idle.
Five categories are never deleted:

* Active recordings.
* Sessions with a video render in progress or queued.
* Unfinished sessions.
* Sessions whose `session.json` cannot be read.
* Anything that is not a plain directory containing `session.json` directly
  under a plain net directory.

Symbolic links inside the archive are never followed during deletion (though
`root` itself may be a symlink).

A session interrupted by a crash or power loss is marked `crashed` on the next
startup. Its FLAC audio remains valid without repair. On startup, the recorder
rebuilds `log.csv`, `checkins.txt`, and the over and rejoin counts in
`session.json` from `log.jsonl`. An over that was in progress at the time of the
crash retains its audio file in `overs/` but has no entry in the rebuilt
summaries. The dropped frame count is not recoverable and is recorded as `0`.

## The D-Star vocoder

M17 decoding uses a bundled codec. D-Star voice uses AMBE, which requires either
a hardware USB vocoder dongle (ThumbDV or DVstick) or the built-in software
vocoder:

```toml
[vocoder]
dstar = "dongle"      # or "software"
trusted_serials = []
```

* **`"dongle"`** (default): uses a hardware vocoder stick. Because opening a
  non-vocoder serial port (such as a radio interface) can key a transmitter, the
  recorder opens **only** USB devices whose serial number is listed in
  `trusted_serials`. A D-Star net configured with `dstar = "dongle"` and an
  empty `trusted_serials` list is rejected by `check`. This key has the same
  meaning as `trusted_serials` in `node.toml`.
* **`"software"`**: uses Bruce Perens' built-in D-Star software vocoder without
  opening any serial port. Requires a build with the `dstar-soft-ambe` feature
  (included in `--features release`); `check` rejects D-Star nets on
  `"software"` in builds without it. This vocoder applies to D-Star only; the
  AMBE+2 codec used by DMR, NXDN, and Fusion is patented until 2028 and is not
  supported.

Hardware dongles are opened **only when a D-Star net starts**, not at daemon
startup. Recorders configured exclusively for M17 nets (or idle between nets)
never touch USB serial ports.

### Adding your stick to the list

Find your dongle's USB serial number without opening any serial port:

* **macOS**: run `system_profiler SPUSBDataType`, locate the ThumbDV or DV3000
  entry, and read its **Serial Number** field.
* **Linux**: run `lsusb -v` and read the `iSerial` field for the device.
* **With `astar-server`**: if built with `--features vocoder`, run
  `astar-server vocoder list --config node.toml` to list vocoder-class USB
  devices without opening them.

Add the serial to `netrec.toml` (example placeholder):

```toml
[vocoder]
dstar = "dongle"
trusted_serials = ["AB12CD34"]
```

Only list ThumbDV or DV3000 devices. Opening a radio interface's serial port can
key a transmitter; see the
[server configuration page](server/configuration.md#vocoder-trusted-ambe-vocoder-sticks)
for details.

## What is coming

Planned features not yet implemented (their config keys are currently ignored or
rejected):

* **AllStarLink and EchoLink nets.** Each requires its own identity (a
  registered AllStar node or validated EchoLink login). Currently rejected as
  `"not yet supported"`.
* **Reflector lookup by name**, allowing `reflector = "M17-XYZ"` instead of
  `host` and `port`.
* **Automatic YouTube video upload** after a net (`youtube_upload`).
* **Browser-based Go Live controls** on `astar-server`'s recordings page.
* **SSTV images in videos and live streams.** Images are currently saved and
  displayed on the recordings page, but not rendered into `video.mp4` or live
  streams.
