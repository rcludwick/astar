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

astar can also send a picture of your own. That part is hidden until you turn it
on, because it keys your transmitter for as long as the picture takes; see
[Sending a picture](#sending-a-picture). Receiving works without it and never
transmits anything.

SSTV is available in the macOS app. The Windows/Linux client is paused and does
not support SSTV yet, and `astar-server` neither decodes nor sends images. To
save SSTV images from recorded nets, see the
[net recorder](../netrec.md#sstv-pictures).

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
* **Advanced** holds one switch, **Show Send Picture**, marked
  **Experimental**, which is off until you turn it on. See [Sending a picture](#sending-a-picture).

SSTV settings are local to this Mac. They are excluded from exported
`.astarconfig` files, and importing a file cannot change them, so no file can
turn sending on for you.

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

## Sending a picture

!!! warning "Sending is experimental"
    Send Picture is new, and it has had little use on real nodes and nets
    yet. The app marks it **Experimental** wherever you turn it on or start
    it. A picture that leaves astar cleanly can still arrive damaged after
    several hops, and how it behaves may change in later releases. If a
    picture you sent came out wrong at the other end, please say so in an
    issue, with the mode and the network.

Sending a picture means your transmitter stays keyed while astar plays the
picture's tones into the call in place of your microphone. The shortest mode
takes 42 seconds, and the longest takes over four and a half minutes.

Identifying your station is still up to you. astar does not put your callsign on
the picture or announce it, so identify by voice before or after, as your
license requires.

### Turn on the Send Picture button

1. Open Settings → **SSTV** and click **Advanced**.
2. Turn on **Show Send Picture**.

From then on, an **SSTV** card with a **Send Picture…** button sits under the
call card whenever you are on a call. While the switch is off, the engine inside
astar refuses to send a picture at all, so the switch does more than hide the
button. Turning it off while a picture is going out stops the picture.

If there is no **Advanced** row, your copy of astar was
[built without the sender](../build/prerequisites.md#sstv-sending).

Sometimes the button is greyed out, and the reason is beside it:

| What it says | Why |
|---|---|
| M17 can’t carry a picture | Only AllStarLink and EchoLink calls can. The other networks are named the same way. |
| Not while transmitting is disabled | The call card's switch is at **TX disabled**, which is listen-only mode. Turn it back on first. |
| Not while transmitting | You, or something else on this Mac, has the transmitter keyed. |
| Not while a picture is being received | Wait for the incoming picture to finish. |

### Choose the image, mode and framing

Click **Send Picture…**. A sheet opens, and nothing is transmitted until you
press **Send** in it.

**The image.** Click **Choose Image…**, or drop an image anywhere on the sheet.
You can drag a file from Finder, or the image itself from an app such as Photos
or a web browser. A link to an image is not accepted: astar never downloads
anything to send. Photos are turned the right way up, and transparent areas go
out white.

**The test card.** If you only want to check a link, click **Use Test Image**
instead. It loads a picture drawn for the mode you have chosen, with colour
bars, grey steps, fine lines, your callsign and the mode's name. The card is
redrawn at the exact size of each mode, so changing the mode gives you a fresh
card. Loading it sends nothing: only **Send** transmits it. At the far end, the
mode name on the card shows which mode the receiver decoded. Colour bars that
look smeared or slanted point to a timing drift, and how crisp the fine lines
are shows the sharpness the link keeps.

**The preview.** This is the finished picture, already cut to the mode's size,
and it is exactly what will be sent. While a new image, mode or framing is being
prepared, **Send** is greyed out until the preview has caught up.

**The mode.** The **mode** is the SSTV format: how many pixels the picture has
and how long it takes. The receiving end recognizes it from the picture's
header, so you don't have to agree on one first.

| Mode | Size | Keyed for | Shortest transmit time-out that fits |
|---|---|---|---|
| Robot 36 | 320 × 240 | 42 s | 1 min |
| Scottie 1 | 320 × 256 | 1 min 56 s | 2 min |
| Scottie 2 | 320 × 256 | 1 min 18 s | 2 min |
| Scottie DX | 320 × 256 | 4 min 35 s | 5 min |
| Martin 1 | 320 × 256 | 2 min 1 s | 3 min |
| Martin 2 | 320 × 256 | 1 min 5 s | 2 min |
| PD120 | 640 × 496 | 2 min 13 s | 3 min |
| PD180 | 640 × 496 | 3 min 14 s | 4 min |

The times are a few seconds longer than the ones in
[the common modes](#the-common-modes) because they include the header and the
silence astar sends around the picture. The sheet starts at Scottie 2 the first time, and
after that at the mode you picked last.

**The framing.** Your image is rarely the same shape as the mode. **Fill**
covers the whole picture and crops what is left over. **Fit** keeps the whole
image and puts black bars beside it, or above and below. The sheet always starts
at **Fill**.

Under the controls, the sheet says how long your transmitter will be keyed, and
anything else worth knowing, such as a mode that is too long.

While the sheet is open, Space is not push-to-talk. It presses whichever control
has the keyboard focus, as it does in any Mac dialog, and that can be **Send** if
you have tabbed to it. **Send** has no keyboard shortcut of its own.

### While the picture goes out

Press **Send**, and the sheet closes as soon as the picture has started. The
card under the call now shows how far it has got, for example **Sending
Scottie 2 · 0:32 of 1:18**, with a **Stop** button. The call card shows you as
transmitting the whole time.

For the first four seconds the card says **Starting…**, and what goes out is
silence. An AllStarLink node smooths out uneven network delay with a small
store of audio called a **jitter buffer**. In the first seconds after you key
up, that buffer is still settling, and it settles by throwing away short pieces
of audio. The picture's header lasts only a fraction of a second, and a piece
lost there can lose the whole picture for everyone. Four seconds of silence
puts the header after the settling.

You can stop a picture in any of these ways:

* Click **Stop** on the card.
* Press any push-to-talk control: the on-screen button, Space, the PTT switch of
  a USB radio interface, or a Bluetooth button. That press only stops the
  picture. To talk, let go and press again.
* Turn on listen-only mode with the call card's **TX enabled** switch, turn off
  **Show Send Picture**, or end the call.

Pressing **Cancel** right after **Send**, before the sheet has closed, stops the
picture too.

VOX, which keys when it hears you speak, cannot stop a picture or talk over it.
If you are already talking when the picture ends, VOX waits: pause for longer
than its **Hang Timeout**, then start again, and it keys as usual.

When the picture ends, the card says how for a few seconds: **Picture sent**,
**Stopped**, **Cut off by the transmit time limit**, or **The call ended**.

### Pictures and the transmit time-out

astar never transmits for longer than the **transmit time-out** in Settings →
**Transmit**, which is 2 minutes unless you change it. Pictures get no exception,
and sending one never changes the setting. If the mode you picked is longer than
the time-out, the sheet says so and **Send** stays greyed out. Raise the
time-out, or pick a shorter mode.

The limit can still cut off a picture that has started, for example if you lower
the time-out while it is going out. The card then says **Cut off by the transmit
time limit**. The picture does not carry on from where it stopped: raise the
time-out or choose a shorter mode, then send it again.

The node or repeater at the other end may have a time limit of its own, which
astar cannot see. If your pictures always stop at the same point for other
people while the card says **Picture sent**, try a shorter mode.

### Pictures on EchoLink

EchoLink carries sound with GSM, a codec made for speech, and it blurs the
tones a picture is made of. Pictures get through, but they come out softer than
on AllStarLink, and the sheet reminds you of this on an EchoLink call.

## Why pictures come out clean

SSTV is much more sensitive to timing errors than voice. Each scan line starts
with a 1200 Hz **sync pulse**; a single 20 ms audio dropout shifts all
subsequent lines by 20 ms, tearing the image diagonally.

To prevent timing distortion over VoIP links, astar applies four measures
during reception:

* **A header reader with slack.** The VIS header names the mode in eight
  30 ms bits. A link that slips an extra 20 ms of audio into those bits throws
  the standard decoder off, and it would start nothing. astar reads the header
  a second way: it measures how long each run of bits lasts and shares the
  eight bits out by length, so an extra 20 ms rounds away. When that reading
  finds a valid header the standard decoder missed, astar decodes the picture
  in the mode it names. A header whose bits don't add up (a bad parity bit, or
  noise) still starts nothing.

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
astar's fork of the **`sstv`** crate by Tobias Klockau, whose encoder also makes
the tones of the pictures you send (MIT; see `LICENSE-EXCEPTIONS.md` §14).
