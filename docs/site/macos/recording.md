---
icon: lucide/circle-dot
---

# Recording

astar can record calls to [FLAC](https://xiph.org/flac/) audio files on your
Mac, capturing received audio, transmitted audio, or both. You can start
recording manually during a call or enable automatic recording for every
connection. FLAC is a lossless format supported by Music, QuickTime Player, VLC,
and standard audio editors.

Recording is available in the macOS app. The Windows/Linux client is paused and
does not support recording yet.

## Recording a net

Connect to a node or reflector as usual. Once the connection is **answered**,
the **Record** button beside the talk control becomes enabled. While astar is
still dialing, the button remains grayed out.

Click **Record** or press **⌘R** to start. Three indicators update:

* The gray circle on the button turns red, and an elapsed timer appears beside
  it (`00:42`, or `1:02:03` past one hour).
* The menu bar icon displays a small red dot in its bottom-right corner,
  remaining visible while the window is closed.
* VoiceOver announces the button as "Recording, 42 seconds" instead of "Record".

Click **Record** or press **⌘R** again to stop. Disconnecting, a remote
hangup, or quitting astar also stops recording and finalizes the FLAC file with
its duration header intact.

Files are saved to `~/Music/astar Recordings` by default (see
[The folder](#the-folder)). Filenames include the start time, network, and
target:

```
2026-10-26 19-00-04 AllStar 2000.flac
2026-10-26 21-15-30 D-Star XLX458 B.flac
```

Timestamps use your Mac's local time with hyphens in place of colons. Slashes
and colons in reflector names are also replaced with hyphens. If a file with the
same name already exists, astar appends a counter (`… AllStar 2000 2.flac`)
instead of overwriting it.

## Recording every connection

To record all calls automatically, enable **Always record** in Settings →
**Recording** (off by default).

When enabled, recording starts automatically when a connection is answered and
stops when it ends, producing one file per connection. You can still use
**Record** (or **⌘R**) to stop a recording early or start a new file during the
same call.

Recordings never span multiple connections. Switching to a **different network**
while recording (for example, from AllStar to M17) finalizes the first file and
starts a new one once the next connection is answered. Dialing another node on
the same network stops the current recording and starts a new one only if
**Always record** is enabled.

## Choosing a layout

A connection has two audio directions: **receive** (the remote station or net)
and **transmit** (your outgoing audio). The **layout** setting in Settings →
**Recording** controls how they are written to disk:

| Layout | What you get | Good for |
|---|---|---|
| **Stereo — Them left, you right** (the default) | One stereo file: receive on the left channel, transmit on the right. | Reviewing your own transmit audio alongside received audio in an editor or player. |
| **Two mono files** | Two synchronized files: `… rx.flac` (receive) and `… tx.flac` (transmit). | Editing or processing each side independently. |
| **Mixed** | One mono file summing both directions. | Sharing a single file that plays back as heard on the air. |

Files are recorded as 16-bit PCM in FLAC at the connection's sample rate.
Inactive directions are filled with silence so both sides remain time-aligned.

## Saving codec frames

Digital voice networks transmit **codec frames** (compressed speech packets,
typically one every 20 ms) that a hardware or software **vocoder** decodes to
audio. astar can save raw received frames prior to decoding and raw transmitted
frames after encoding.

This feature is intended for
[unamblify](https://github.com/rcludwick/unamblify), a separate project for
studying and re-decoding voice codecs, rather than playback. Enable it under
Settings → **Recording** → **Advanced** → **Save codec frames** (off by
default).

When enabled, digital-network recordings also write a `captured/` directory
inside your recordings folder using unamblify's layout:

```
captured/<mode>/manifest.jsonl
captured/<mode>/astar-air/<key>.ambe
captured/<mode>/astar-air/<key>.flac
```

* `<mode>` identifies the codec family.
* Each `.ambe` file contains one transmission's raw frames concatenated with no
  header.
* The matching `.flac` file contains the same transmission decoded to 8 kHz
  mono.
* `manifest.jsonl` records one JSON object per transmission: talker, direction,
  timestamp, frame count, and lost frame positions.
* `<key>` combines timestamp, network, talker, and direction, such as
  `20261026-190004-dstar-W1ABC-rx`.

| Network | Folder under `captured/` | Read by unamblify |
|---|---|---|
| D-Star | `dstar` | yes |
| M17 | `codec2-3200` | yes |
| Fusion (YSF) | `ysf-dmr` | yes |
| NXDN | `nxdn` | no, kept but skipped |
| DMR | `dmr72` | no, kept but skipped |

AllStar and EchoLink carry waveform audio rather than digital vocoder frames, so
they do not create a `captured/` directory.

Because these are off-air recordings without a clean reference original, they
are suitable for listening tests and re-decoding in unamblify, not as paired
training data.

## The folder

Settings → **Recording** displays the recordings folder by its Finder name, with
the full path in its tooltip. The default is `~/Music/astar Recordings`, created
on the first recording.

* **Choose…** selects a different folder for future recordings; existing files
  are not moved.
* **Show in Finder** opens the folder in Finder, creating it if needed. If the
  folder cannot be created, the error appears in red beneath the row.

Recording settings are local to this Mac and are excluded from exported
`.astarconfig` files.

## When recording stops by itself

Two conditions stop a recording automatically. In both cases, the **Record**
button returns to gray, the menu bar dot clears, and a red error message appears
beneath the call controls:

**Low disk space.** astar requires at least **500 MB** of free space on the
target volume. If less is available, clicking **Record** is refused with a
message such as *"disk has only 120 MB free; recording needs 500 MB"*. Active
recordings check free space every 10 seconds and stop cleanly if free space
drops below 500 MB, keeping the finalized file.

**Missing folder.** If the recordings folder is deleted or its external volume
is disconnected, astar detects the failure within a fraction of a second and
stops recording. Choose another folder or reconnect the drive before recording
again.

The error message clears when the call ends or when the next recording starts.

For packet-level captures, see [Packet log](packet-log.md). Incoming SSTV
pictures are saved independently of audio recording; see
[SSTV pictures](sstv.md).
