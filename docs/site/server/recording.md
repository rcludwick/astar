---
icon: lucide/archive
---

# Recording

`astar-server` can record every transmission that passes through the node. Each time a station keys up on any link, the node writes the transmission to its own audio file. You can play these files in a browser, download them individually or as an archive, or pass them to [unamblify](https://github.com/rcludwick/unamblify).

Recording is disabled by default.

## Turning it on

Add a `[recording]` section to `node.toml`. All other keys shown below are at their defaults; setting `enabled = true` is sufficient to enable recording:

```toml
[recording]
enabled = true                       # the default is false
dir = "/var/lib/astar/recordings"    # where the recordings go
max_bytes = "2 GB"                   # the most the folder may hold
max_age_days = 30                    # how long a recording is kept
frames = true                        # also keep the codec frames, for unamblify
```

| Key | Default | Description |
|---|---|---|
| `enabled` | `false` | Record every transmission. |
| `dir` | `"/var/lib/astar/recordings"` | Directory for recordings. Must be an absolute path; created automatically if missing. |
| `max_bytes` | `"2 GB"` | Maximum total size for recordings (minimum `"100 MB"`). `KB`, `MB`, and `GB` are base-10 (`"2 GB"` = 2,000,000,000 bytes); `KiB`, `MiB`, and `GiB` are base-2 (1024); a bare number is bytes. |
| `max_age_days` | `30` | Retention period in days (1 to 3650). |
| `frames` | `true` | Also save raw codec frames for M17 transmissions in unamblify layout (see [below](#feeding-a-download-to-unamblify)). |

The node validates these keys when loading `node.toml` and refuses to start if any key is invalid (for example, a relative `dir` or `max_bytes` under 100 MB), naming the invalid key in the error.

The [settings page](configuration.md) exposes the same options on its **Recordings** card: **Record every transmission**, **Folder**, **Keep at most**, **Keep for days**, and (under advanced rows) **Save codec frames for unamblify**. Changes to this section take effect on the next restart.

## What gets recorded

The node records **one file per transmission**. A transmission (an **over**) starts when audio arrives and ends when audio stops. Two rules determine over boundaries:

* **Gaps under 0.5 seconds remain part of the same over.** Brief pauses or dropped packets do not split a transmission into two files; the gap is filled with silence.
* **Gaps of 0.5 seconds or longer end the over.** The file is closed with 1 second of trailing silence.

Files are saved as mono FLAC (lossless audio supported directly by browsers and audio editors) at the conference sample rate. They are organized into one directory per UTC date and named by start time (UTC), network, and talker:

```
2026-10-27/20261027-010004-allstar-2001.flac
2026-10-27/20261027-010231-m17-W1ABC.flac
2026-10-27/20261027-011500-node-unknown.flac
```

Talker identification comes from node events. For AllStar, it is the node number of the link that keyed up within the previous 2 seconds. For M17, it is the callsign received by the M17 monitor. When the talker cannot be determined, the network is `node` and the talker is `unknown`. When two stations double, the filename uses the first station, and the Recordings page lists both.

Nodes in **parrot mode** do not record because there is no conference mix.

## What recordings contain

The recorder attaches to the conference as a receive-only listener and cannot transmit. It records the full conference mix: every AllStar link, the M17 monitor, and a Discord bridge if active (including audio from the Discord voice channel).

Retention and sharing of recordings are the node operator's responsibility. Notify participants on your net or Discord channel if applicable.

## Keeping the disk in check

The node enforces both configured limits:

* Recordings older than `max_age_days` are deleted.
* Remaining recordings are summed and deleted **oldest first** until total size is within `max_bytes`.

Pruning runs at startup, after each over finishes writing, and once per hour so old recordings still expire on idle nodes. A scheduled check never interrupts an active over; it waits until the over finishes.

The node only counts and deletes files it created. Audio files are tracked in `index.jsonl` inside the recordings directory, and codec-frame files are tracked in `manifest.jsonl` files under `captured/`. Other files placed in the directory are ignored.

Independently of `max_bytes`, the node requires at least **500 MB** of free space on the recordings filesystem. Below 500 MB free, it does not start new files, and an in-progress over is truncated cleanly (retaining what was already written). While paused, the Recordings page displays a red banner: *"Under 500 MB free on the recordings disk — nothing new is recorded until there is room again."* Recording resumes automatically once space is available.

## The Recordings page

Open **Recordings →** at the top of the node page, or navigate directly to `/admin/recordings`. Access is restricted to admins, like the rest of `/admin`: signed-in listeners are refused, and loopback requests on the control port act as the console admin by default (see [Signing in](admin.md#where-you-sign-in)). The `/admin` prefix applies only on the public listener; on the control port, the page is served at `/recordings`.

The page lists overs newest first with timestamp, duration, talker, network, and file size. Each row has three controls:

* **Play** plays the recording in the browser with HTTP range support for seeking, switching to **Pause** during playback.
* **Download** downloads the `.flac` file.
* **Delete** prompts *"Delete the recording from … ? This cannot be undone."* and deletes the file on confirmation.

The status badge at the top reports the current recorder state: recording an over, idle, waiting for a conference, or stopped due to low disk space. If recording is disabled in `node.toml`, the page states this and links to the **Recordings** card in Settings.

## Downloading everything

**Download all** at the top of the page streams all recordings as a `.tar` archive from `/admin/recordings.tar`. The archive is streamed on the fly one file at a time, requiring no extra disk space and allowing recording and pruning to continue concurrently. A recording deleted mid-download is omitted from the archive.

Downloads and **Play** share the per-client stream slot limit with live audio and event streams: on the public listener, each client address is limited to 4 concurrent streams (shared by all clients behind the same proxy or NAT address).

Append `?since=` with an RFC 3339 timestamp to include only recordings that started at or after that time (for example, October 26 onward):

```
/admin/recordings.tar?since=2026-10-26T00:00:00Z
```

On the node itself, you can fetch the archive with `curl` against the loopback control port without signing in:

```bash
curl -o recordings.tar 'http://127.0.0.1:8730/recordings.tar?since=2026-10-26T00:00:00Z'
```

From a remote machine, open an SSH tunnel first (`ssh -N -L 8730:127.0.0.1:8730 <user>@<node-host>`) and run the same command locally. An invalid `since` parameter is rejected with *"since must be an RFC 3339 time"*.

Archive structure:

```
recordings/index.jsonl
recordings/2026-10-27/20261027-010004-allstar-2001.flac
captured/codec2-3200/manifest.jsonl
captured/codec2-3200/astar-air/20261027-010231-m17-W1ABC-rx.ambe
captured/codec2-3200/astar-air/20261027-010231-m17-W1ABC-rx.flac
```

`recordings/` contains the audio files and `index.jsonl`. `captured/` contains codec frames and is included only when `frames = true` and M17 traffic has been recorded.

## Feeding a download to unamblify

Digital modes transmit speech as compressed **codec frames** that a vocoder decodes into audio. M17 uses Codec 2 at 3200 bit/s. When `frames = true`, the node saves each M17 over's raw received frames alongside the decoded audio in the layout expected by unamblify:

* `captured/<mode>/astar-air/<key>.ambe`: raw concatenated frames without a header.
* `captured/<mode>/astar-air/<key>.flac`: decoded audio (8 kHz mono).
* `captured/<mode>/manifest.jsonl`: one JSON line per over.

To use an archive with unamblify:

1. Extract it into an empty directory: `mkdir air && tar -xf recordings.tar -C air`.
2. Point unamblify's data root at the directory containing `captured/`, using `--data-root air` or `UNAMBLIFY_DATA`.
3. Verify the files: `unamblify verify --data-root air --mode codec2-3200`.

unamblify reads the `dstar`, `ysf-dmr`, and `codec2-3200` directories. The `nxdn` and `dmr72` directories that the macOS app can write are preserved, but unamblify skips them.

For a debugging capture of raw voice packets rather than recorded audio, see [Packet log](packet-log.md).

Because these are off-air recordings without a clean reference source, they are suitable for listening tests and re-decoding, not for training pairs.
