---
icon: lucide/bug
---

# Packet log

The packet log is a debugging tool. When started from the Recordings page, `astar-server` writes raw voice packets from all live calls to disk as they arrive, allowing inspection in Wireshark to see exact packet contents and timing. Capture runs until manually stopped and includes calls that start while capture is active.

Nothing is captured until you start a capture, and the capture control is only shown when Debug mode is enabled.

For file format details, privacy considerations, and analysis instructions, see [Packet logs](../reference/packet-logs.md). This page covers configuration and controls.

## Turning on Debug mode

Add a `[packet_log]` table to `node.toml`. All other keys shown below are at their defaults; setting `debug_mode = true` is sufficient to enable the control:

```toml
[packet_log]
debug_mode = true                    # the default is false
dir = "/var/lib/astar/packet-logs"   # where the logs go
max_bytes = "1 GB"                   # the most the folder may hold
```

| Key | Default | Description |
|---|---|---|
| `debug_mode` | `false` | Show the **Capture packets** button on the Recordings page. Does not start capturing automatically. |
| `dir` | `"/var/lib/astar/packet-logs"` | Directory for packet logs. Must be an absolute path; created automatically if missing. May be a symlink to another directory (for example, on a larger volume). |
| `max_bytes` | `"1 GB"` | Maximum total size for the directory (minimum `"100 MB"`). Uses the same units as [`[recording]`](configuration.md#recording-recording-every-transmission). When exceeded, the oldest closed logs are deleted first. |

Unknown keys are rejected. The node validates this table on startup and refuses to start if any key is invalid (such as a relative `dir` or `max_bytes` under 100 MB), naming the invalid key in the error.

The [settings page](configuration.md) includes a **Packet log** card with the same fields (**Debug mode**, **Folder**, **Keep at most**) between **Recordings** and **Advanced**. Changes take effect immediately on Save without a restart. Saving the card stops any active capture, so restart capture afterward if needed. Restarting the node always resets capture to off, even when Debug mode is enabled.

If `[packet_log]` is omitted from `node.toml`, the button is not shown and node behavior is unchanged.

## Capturing packets

Open the admin **Recordings** page. With Debug mode enabled, a **Capture packets** button appears in the header next to **Download all**. Clicking it switches the button to **Stop capture** and displays an amber **Capturing packets** badge. Screen readers announce "Capture started." and "Capture stopped."

While active, a log file is created on each call's first voice packet. Calls already in progress when capture starts are captured from their next voice packet onward.

If the size limit is reached, the disk fills, or a write fails, capture stops automatically. The badge clears, the button reverts to **Capture packets**, and an error banner on the card explains the failure. Free space and click **Capture packets** to resume (which also clears the banner), or disable Debug mode to clear the banner. The status updates while the Recordings page is open or on the next page load.

Starting a capture fails immediately if the target directory is not writable, rather than waiting for the first call.

## Getting the logs

A **Packet logs** card appears below the list of overs. Each row represents one log file and shows its size, timestamp, download links for the `.pcap` and companion `.jitter.jsonl` files, and a delete button. Long calls are split into multiple files (`... part 2`, `... part 3`, etc.), each listed as its own row. While a call is actively writing to a log, its delete button is grayed out and deletion is disallowed.

Downloading an open log returns the bytes written up to the moment you click, so the final record may be partial; Wireshark reads all complete records up to that point.

The card remains available to list, download, and delete existing logs even when Debug mode is turned off, as long as `[packet_log]` is present in `node.toml`. If `[packet_log]` is absent, these endpoints return `packet log is off`.

All four packet log routes (`GET /packet-logs/state`, `GET /packet-logs/file`, `POST /packet-logs/delete`, and `POST /packet-logs/capture`) are admin-only and inaccessible to read-only listeners or anonymous visitors. Files are referenced strictly by the filename returned in the listing, never by path. `POST /packet-logs/capture` accepts an explicit target state (`{"capturing": true}` or `{"capturing": false}`) rather than a toggle, and returns `409` if Debug mode is off.

## Using a log

Click **Capture packets** before reproducing the issue, note the timestamp when it occurs, click **Stop capture**, and download the corresponding `.pcap` file. See [Packet logs](../reference/packet-logs.md) for instructions on measuring jitter/delay and extracting audio.
