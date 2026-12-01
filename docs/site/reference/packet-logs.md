---
icon: lucide/bug
---

# Packet logs

A **packet log** captures raw received voice packets during a call, stamped with
their arrival times before astar processes or plays them back. This separates
network-side audio problems from local playback issues and makes packet delay
and jitter measurable, which an audio recording alone cannot show.

This page documents the file format, privacy considerations, and analysis tools.
See [macOS app](../macos/packet-log.md) and
[astar-server](../server/packet-log.md) for how to start and stop captures.
Packet logging is a debugging tool: nothing is captured until you press the
capture button, it works on all supported networks, and it runs independently of
audio recording.

## What is in a log

Each captured call produces a pair of files sharing the same base name:

```
2026-11-05 19-29-06 EchoLink WA7ABU-R.pcap
2026-11-05 19-29-06 EchoLink WA7ABU-R.jitter.jsonl
```

* The **`.pcap` file** holds the received voice packets in standard pcap format
  readable by Wireshark, `tshark`, and `tcpdump`. Each packet is stored as a UDP
  datagram with its IP addresses, ports, and nanosecond arrival timestamp. There
  is no Ethernet header; Wireshark displays the link type as "Raw IP".
* The **`.jitter.jsonl` file** (the **companion file**) logs jitter buffer state
  roughly once per second in JSON Lines format (one JSON object per line). See
  [Reading the companion file](#reading-the-companion-file) for all fields.

Only packets carrying voice data are written. Each network uses an allowlist
that checks the leading bytes and packet length; unrecognized packets are
excluded:

| Network | Written | Left out |
|---|---|---|
| AllStar (IAX2) | Voice frames, full and mini | Every IAX command (NEW, AUTHREQ, AUTHREP, REGREQ, REGAUTH and the rest), control frames, DTMF, text |
| EchoLink | The 144-byte audio datagrams on the audio port | Info and chat on the audio port, and the whole control port |
| M17 | The 54-byte stream packets | Connect, acknowledge, ping, pong, disconnect |
| D-Star | The `DSVT` header and voice packets | Connect, acknowledge, keepalive, unlink |
| Fusion (YSF) | `YSFD` data packets | Poll, unlink, status and info packets |
| NXDN | `NXDND` data packets | Poll and unlink packets |
| DMR | `DMRD` data packets | The login exchange, rejections, pings and closes |

Inbound AllStar calls are logged starting from the first frame, before the call
is answered.

## What is never in a log

Credentials and secrets are never written to packet logs. The IAX2 login (node
secret and challenge), EchoLink password, portal account, and DMR password hash
travel on paths the logger does not tap. Outbound packets transmitted by astar
are not logged; only *received* packets are written.

## Privacy

Although packet logs contain no passwords, they still contain:

* **Other operators' voices**, just like an audio recording.
* **IP addresses**: both the remote station's and the local machine's.
* **Callsigns**, embedded in D-Star, M17, Fusion, and DMR packets.
* **Short text and GPS positions** sent over the air. D-Star slow data, DMR data
  bursts, and Fusion data frames use the same packet types as voice and are
  included in the log.

Treat packet logs with the same privacy care as audio recordings before sharing
them.

## Opening a log in Wireshark

Open the `.pcap` file in [Wireshark](https://www.wireshark.org/) or inspect it
with `tshark -r file.pcap`:

* **AllStar** is dissected as IAX2 (port 4569). Wireshark displays frame types,
  timestamps, and call numbers.
* **The other six networks** appear as plain UDP. Wireshark does not dissect
  their payloads, but arrival times, lengths, and raw payload bytes are
  available for delay analysis.
* **EchoLink** packets start with `C0 03`, which resembles an RTP version 3
  header. Using *Decode As → RTP* fails with "Version: Unknown (3)"; use the
  `tshark` commands below instead.

Calls routed over WireGuard are logged as inner datagrams with the tunnel IP
addresses.

## Encryption

Packets are logged decrypted. The tap sits above WireGuard, so tunneled traffic
is logged as inner datagrams after decryption. None of the supported networks
encrypt media in transit to or from astar.

One exception applies: an M17 sender can encrypt its voice end-to-end with a key
astar does not hold. Because astar cannot decrypt it, the log stores those
packets as received, still encrypted.

## Measuring delay

Each EchoLink audio packet carries a 16-bit big-endian **sequence number** in
payload bytes 2 and 3 (0-indexed) that increments by 1 per packet. Because the
sender transmits one packet every 80 ms, packet *n* should arrive approximately
*n* × 80 ms after packet 0.

Subtracting *n* × 80 ms from each packet's arrival time isolates relative delay:

```sh
tshark -r call.pcap -T fields -e frame.time_epoch -e udp.payload |
python3 -c '
import sys
t0 = None
for line in sys.stdin:
    t, hexbytes = line.split()
    seq = int.from_bytes(bytes.fromhex(hexbytes)[2:4], "big")
    delay = float(t) - seq * 0.08
    t0 = delay if t0 is None else t0
    print(seq, round((delay - t0) * 1000, 1))
'
```

Each output line prints the sequence number and the arrival offset in
milliseconds relative to packet 0:

* A **flat line** near 0 indicates steady on-time arrivals.
* A **rising line** indicates growing delay (the sender's clock is slower than
  yours, or packets are being buffered and released in bursts).
* **Spread around the line** is jitter (a few milliseconds is normal).

The 16-bit sequence number wraps after 65,536 packets (about 87 minutes). Start
a new measurement after a wrap or whenever the sequence resets.

Delay can also be inspected via `depth_ms` in the companion file.

## Reading the companion file

The first line is a header identifying the capture:

```json
{"astar_packet_log":1,"network":"echolink","codec":null,"label":"EchoLink WA7ABU-R","local":"192.0.2.1:5198","peer":"203.0.113.7:5198","started_at":"2026-11-06T02:29:06Z","version":"0.1.20-beta","part":1}
```

An AllStar header has the same structure, with `"network":"allstar","codec":"ulaw"`.

* `network` and `label` identify the call.
* `codec` records the negotiated codec for AllStar calls (needed because a
  mid-call capture may not include a full frame that states the codec). It is
  `null` on other networks where the codec is fixed or self-describing, and
  `null` on AllStar if the codec is unknown.
* `local` and `peer` are the endpoint addresses, `started_at` is UTC, `version`
  is the astar version, and `part` is `1` unless the log was split (see
  [Limits](#limits)).

Subsequent lines are written about once per second:

```json
{"ts_ns":1793000000123456789,"packets":412,"dropped":0,"depth_ms":60,"jitter_ms":14,"lost":3,"late":0,"ooo":0,"underruns":0}
```

| Field | Meaning |
|---|---|
| `ts_ns` | Write timestamp in nanoseconds since the Unix epoch. Uses the same clock as the `.pcap` packet timestamps so rows align with packets. |
| `packets` | Packets written to this file so far. |
| `dropped` | Packets that were not written to the file for any reason. A dropped packet looks like network loss in the `.pcap`, so check this field before attributing loss to the network. |
| `depth_ms` | Jitter buffer depth: how much received audio is queued to absorb network jitter. |
| `jitter_ms` | Estimated packet arrival jitter. |
| `lost` | Frames counted as lost by the buffer, including frames intentionally skipped to shrink an over-deep buffer. |
| `late` | Frames that arrived after their playout time and were discarded. |
| `ooo` | Frames that arrived out of order and were reordered. |
| `underruns` | Number of times the output ran out of audio to play. |

`depth_ms` measures only the jitter buffer, not total end-to-end latency. The
mixer, output bus, and audio device add additional delay after the jitter
buffer.

A `null` field means the metric does not apply to that call (distinct from `0`):

* **Outbound AllStar and EchoLink calls** use a jitter buffer, so all fields are
  populated.
* **Digital networks** (M17, D-Star, Fusion, NXDN, DMR) do not use a jitter
  buffer, so `depth_ms`, `jitter_ms`, `lost`, `late`, and `ooo` are `null`.
  `underruns` is populated when the call has a voice route.
* **AllStar conference members and EchoLink server members** pass raw frames to
  the conference, so all jitter fields are `null`. `packets` and `dropped` are
  always populated.

The final line records why the file closed:

```json
{"end":"hangup","ts_ns":1793000330000000000,"packets":4120,"dropped":0}
```

| `end` | Why |
|---|---|
| `hangup` | The call ended. |
| `stopped` | Capture was stopped via the capture button, disabling Debug mode, saving settings, or quitting astar while the call was active. |
| `continued` | The call continues in the next part file. |
| `limit` | The log folder reached its size limit with only open logs remaining. |
| `disk_low` | Free disk space fell below 500 MB. |
| `write_error` | A disk write failed. |

A file without a final `end` line indicates that astar or the host terminated
unexpectedly.

## Hearing the audio

Each EchoLink packet is 144 bytes: a 12-byte header followed by 132 bytes of
audio (four 33-byte GSM 06.10 frames). Stripping the 12-byte header and
concatenating the payloads produces a `.gsm` file that
[sox](https://sox.sourceforge.net/) can convert to WAV:

```sh
tshark -r call.pcap -T fields -e udp.payload |
  cut -c25- | tr -d '\n' | xxd -r -p > call.gsm
sox call.gsm call.wav
```

`cut -c25-` removes the first 24 hex characters (12 header bytes) from each
line.

This concatenates packets in arrival order without inserting silence for lost
packets, so timing shifts where packets were dropped. It is intended for
checking whether an audio artifact (such as echo) was already present in the
received packets.

## Limits

* **Captures start immediately on press.** A capture can begin mid-transmission,
  so a D-Star capture may lack that over's header, and AllStar mini frames carry
  only 16-bit timestamps until the next full frame arrives.
* **Idle captures create no files.** The log file opens on the first voice
  packet; if no voice packets arrive, nothing is written.
* **Timestamps are recorded in user space.** Each packet is stamped right after
  astar reads it rather than by the NIC. If the receive thread is briefly busy
  (for example, waiting on a slow vocoder), packets may appear in a small burst
  with nearly identical timestamps.
* **Drops are counted rather than blocking audio.** Logging never stalls a call.
  If the writer falls behind, the buffer pool is exhausted, or a datagram
  exceeds 2,048 bytes, the packet is dropped and counted in `dropped`.
* **Long calls split into parts.** When a file reaches one-sixteenth of the
  configured size limit, it closes with `end` set to `continued` and continues
  in a new file pair (`… part 2.pcap`, `… part 3.pcap`, etc.), each with its own
  companion file. Short calls produce a single pair.
* **The size limit is enforced during capture.** When the folder exceeds its
  size limit, closed logs are deleted oldest first. Open logs are never deleted,
  and unrelated files in the folder are left untouched.
* **Open logs can be downloaded.** Downloading an active log returns its current
  size and may end mid-record; Wireshark reads all complete records and warns
  about the truncated final packet.
