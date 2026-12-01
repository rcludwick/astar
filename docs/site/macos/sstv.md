---
icon: lucide/image
---

# SSTV pictures

**SSTV** (slow-scan television) transmits still images as audio tones between
1100 and 2300 Hz, one scan line at a time, preceded by a short header tone
burst.

astar decodes incoming SSTV transmissions automatically. When a picture starts
during a call, a picture card appears below the call card showing progress. When
reception finishes, the decoded image is displayed in the card, saved as a PNG
file, and added to the gallery window.

SSTV decoding is available in the macOS app. The Windows/Linux client is paused
and does not support SSTV yet, and `astar-server` does not decode images. To
save SSTV images from recorded nets, see the
[net recorder](../netrec.md#sstv-pictures).

## astar never sends a picture

astar is **receive-only** for SSTV. No picture encoder or transmit control is
included in any shipping build. Enabling SSTV decoding only analyzes incoming
audio and does not affect transmitted audio.

## Which networks can carry a picture

SSTV requires the network codec to preserve audio tones accurately:

| Network | Codec | Does a picture get through? |
|---|---|---|
| AllStarLink | G.711 µ-law, 16-bit linear, or GSM | Yes. G.711 µ-law and 16-bit linear are waveform codecs that preserve tones cleanly; GSM introduces slight smearing. |
| EchoLink | GSM 06.10 | Usually, with some smearing. |
| M17 | Codec 2 | No. |
| D-Star | AMBE | No. |

M17, D-Star, System Fusion, DMR, and NXDN use speech **vocoders** that model
vocal parameters and synthesize speech at the receiver rather than preserving
raw waveforms. Non-speech tones such as SSTV do not survive vocoder encoding.
In practice, SSTV works on AllStarLink and EchoLink.

## Turning it on

SSTV decoding is enabled by default. Configure it in Settings → **SSTV**:

* **Decode SSTV pictures** toggles decoding on or off. It processes incoming
  audio already being played, using a small amount of CPU.
* The folder row shows the save location (`~/Pictures/astar SSTV` by default).
  **Choose…** selects another folder without moving existing files. **Show in
  Finder** opens the folder, creating it if needed; any creation error appears
  in red beneath the row.
* **Show Pictures** opens the gallery window.

SSTV settings are local to this Mac and are excluded from exported
`.astarconfig` files.

## Watching a picture come in

Every SSTV transmission begins with a **VIS header** (about 1/3 second of tones)
that identifies the **mode** (resolution, line duration, and color order). astar
starts decoding only upon detecting a valid VIS header.

When a header is detected, the picture card appears:

* The frame matches the mode's aspect ratio and fills downward in your accent
  color with a progress line at the current scan row.
* The status line shows the mode and elapsed/total time, for example
  **Receiving PD120 · 0:48 of 2:06**.
* Below the status line are the mode, talker (when provided by the network), and
  timestamp.

The decoded image is rendered after reception completes because astar aligns
scan-line timing across the full recording before decoding (see
[Why pictures come out clean](#why-pictures-come-out-clean)).

When complete, the card displays the image with a green **Saved** badge. The
card remains visible after the call ends until you click **×** or another
picture starts. Click **All Pictures** in the card header to open the gallery.

### The common modes

| Mode | Size | Length | Heard on |
|---|---|---|---|
| Robot 36 | 320 × 240 | 36 s | VHF/FM and repeaters |
| Martin 1 | 320 × 256 | 1:54 | HF, mostly in Europe |
| Scottie 1 | 320 × 256 | 1:50 | HF, mostly in the US |
| Scottie DX | 320 × 256 | 4:29 | weak-signal HF |
| PD120 | 640 × 496 | 2:06 | the ISS |
| PD180 | 640 × 496 | 3:07 | the ISS |

astar also supports PD240, Robot 24 and 72, Martin 2, Scottie 2, Wraase SC-2
120 and 180, and black-and-white Robot modes (less common and less extensively
tested).

## Partial and lost pictures

If a transmission ends early (the sender unkeys, the link drops, or the call
ends), astar treats **2 seconds of silence** during reception as signal loss:

* If at least **half** of the scan lines were received, the image is saved. The
  card displays it with an orange **Partial picture saved** status, and the
  gallery marks it **Partial**.
* If fewer than half of the lines arrived, nothing is saved and the card shows
  **Picture lost** in red.

False VIS triggers followed by noise are discarded in the same way, showing
**Picture lost** rather than saving static.

On AllStarLink, if the live decode fails or is discarded as noise, astar
attempts a second decode from the captured voice packets (see
[The packets behind an AllStarLink picture](#the-packets-behind-an-allstarlink-picture)).
If that pass recovers at least half of the lines, the image is saved.

## Where the files go

Each saved image is written as a PNG in the SSTV folder. Filenames include the
start timestamp, network, mode (without spaces), and talker callsign when
available:

```
2026-11-11 19-04-12 AllStar PD120.png
2026-11-11 19-20-31 EchoLink Robot36 N0CALL.png
```

Timestamps use local time with hyphens instead of colons. If a file with the
same name exists, astar appends a counter (`… PD120 2.png`) instead of
overwriting it. AllStarLink does not report the talker's callsign, so
AllStarLink filenames omit it; EchoLink filenames include it.

Alongside the PNGs, astar maintains `pictures.jsonl` with one JSON line per
saved image: filename, timestamp, network, connected node or conference, mode,
talker, and partial flag. The gallery reads this index.

AllStarLink entries that include a packet capture contain three additional
fields: `packets` (`.pcap` filename), `codec` (such as `ulaw`), and `source`
(`live` or `packets`, indicating which decode was kept).

### The packets behind an AllStarLink picture

AllStarLink pictures also save a matching `.pcap` file:

```
2026-11-11 19-04-12 AllStar PD120.png
2026-11-11 19-04-12 AllStar PD120.pcap
```

This standard packet capture (readable in Wireshark) stores the raw incoming
voice packets from a few seconds before the VIS header to a few seconds after
the end of the picture. For a 2-minute picture, file size is roughly 1.3 MB on
G.711 µ-law (~10 KB/s including headers plus padding), about 2.6 MB on 16-bit
linear, and about 0.5 MB on GSM.

Immediately after reception ends, astar reorders the captured packets by
timestamp, accounts for missing packets, rebuilds the audio stream, and decodes
it again. It keeps whichever result (live or packet-rebuilt) is better under the
same PNG filename. The `.pcap` file is retained so you can re-decode it later,
for example with [`astar-netrec sstv`](../netrec.md#decoding-a-recording-by-hand).

EchoLink pictures do not save a `.pcap` file.

## The gallery

Open the **SSTV Pictures** gallery window from **Show Pictures** in Settings →
SSTV or **All Pictures** on the picture card.

The gallery displays all images indexed in `pictures.jsonl`, newest first, as a
thumbnail grid showing the mode, connected node or conference, talker, and
timestamp. Partial images display an orange **Partial** badge. Double-click an
image, or right-click and choose **Show in Finder**, to locate the file.

New images appear automatically when saved, and files deleted in Finder are
removed from the grid when the window comes forward. PNG files copied manually
into the folder do not appear because they have no entry in `pictures.jsonl`.

## Why pictures come out clean

SSTV is much more sensitive to timing errors than voice. Each scan line starts
with a 1200 Hz **sync pulse**; a single 20 ms audio dropout shifts all
subsequent lines by 20 ms, tearing the image diagonally.

To prevent timing distortion over VoIP links, astar applies three measures
during reception:

* **Sync-pulse re-timing.** Before decoding pixels, astar locates each line's
  sync pulse, detects lost or extra samples, and resamples the audio onto a
  regular grid. Short dropouts are filled from adjacent lines and blended
  vertically; after longer dropouts, astar re-acquires sync pulses even if the
  line phase has shifted.
* **Frozen jitter buffer.** Normally, the jitter buffer drops an occasional
  packet to keep latency bounded when the sender's clock runs slightly fast (see
  [Jitter buffer](first-run.md#jitter-buffer-leave-it-on)). While an SSTV
  picture is being received, the buffer holds steady and drops no packets.
* **Packet-based rebuild on AllStarLink**, as described
  [above](#the-packets-behind-an-allstarlink-picture).

## Credits

SSTV decoding uses **slowrx.rs** by Jason Herald, a Rust port of **slowrx** by
Oona Räisänen (MIT and ISC licenses; see `LICENSE-EXCEPTIONS.md` §10 and
[License](../about/license.md)). Scan-line timing repair is implemented in
astar's fork of the **`sstv`** crate by Tobias Klockau (MIT; see
`LICENSE-EXCEPTIONS.md` §14).
