---
icon: lucide/bug
---

# Packet log

Packet capture is a debugging tool for active calls. When triggered, astar
writes incoming voice packets directly to a capture file as they arrive so you
can inspect timing and payloads in Wireshark (for example, when diagnosing echo
or growing latency). Nothing is captured unless you explicitly start a capture.

For file contents, privacy notes, and analysis instructions, see
[Packet logs](../reference/packet-logs.md). This page covers the macOS app
controls and settings.

Packet logging is available in the macOS app. The Windows/Linux client is paused
and does not include it.

## Turning it on

Open Settings → **Recording** → **Advanced** and enable **Debug mode**. This
adds a capture button next to **Record**; enabling the switch does not start
capturing on its own.

## Capturing a call

During an active call, a ladybug button appears beside **Record**. Click it or
press **⇧⌘R** to start capturing. While active, the icon turns orange and
displays **Capturing**.

Capture stops when you click the button again, when the call ends, or when the
disk-space or size limit is reached. If a capture stops automatically or fails
to start, the reason appears in red under the call controls and in Settings. The
message clears on the next capture attempt, the next call, or when **Debug
mode** is turned off.

The capture button is grayed out while a new call is being dialed.

Output files are created when the first voice packet arrives, so a silent
capture writes no files. Each capture produces a pair of files: the `.pcap`
packet capture and its companion jitter-buffer history.

## The settings

Enabling **Debug mode** reveals two additional rows:

* **Packet logs folder** shows the destination folder by its Finder name, with
  the full path in its tooltip (default: `~/Music/astar Recordings/Packet Logs`).
  **Choose…** selects another folder for subsequent captures without moving
  existing files. **Show in Finder** opens the folder, creating it if needed;
  any creation error appears in red beneath the row.
* **Keep at most** sets the total storage cap: 250 MB, 500 MB, 1 GB (default),
  2 GB, or 5 GB. The cap is enforced during capture by deleting the oldest files
  first. Once captures exist, a line below shows current disk usage.

For reference, an EchoLink call uses roughly 8.5 MB per hour, and full-quality
AllStar uses up to 126 MB per hour. Long calls are split into segments so older
parts are pruned first rather than the most recent audio; see
[Limits](../reference/packet-logs.md#limits).

As with audio recording, packet capture leaves at least 500 MB free on the
target volume.

## What stays on this Mac

Neither captured files nor the **Debug mode** setting are included in exported
`.astarconfig` files. Folder paths are machine-specific, and importing a config
cannot enable packet capture; any imported **Debug mode** setting is ignored.

## Using a log

Start a capture before reproducing the issue, note the timestamp when the
problem occurs, and open the latest `.pcap` file in the packet logs folder. See
[Packet logs](../reference/packet-logs.md) for instructions on measuring latency
and extracting audio.
