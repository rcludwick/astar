---
icon: lucide/cpu
---

# Vocoders (DVstick / ThumbDV)

D-Star, System Fusion, NXDN, and DMR encode voice with AMBE, which astar
decodes using a USB **vocoder stick** (a DVMEGA DVstick 30 or a ThumbDV /
DV3000). You must add a stick once in **Settings → Vocoders** before astar will
use it. P25 uses a software vocoder and requires no stick. D-Star can also use
astar's built-in **software vocoder**. This page covers which vocoder each mode
uses, why sticks must be explicitly added, how to add and remove a stick, and
which hardware models are supported.

## Which vocoder each mode uses

The top of **Settings → Vocoders** lists one row per mode.

**D-Star** provides a picker with two options:

| Choice | What it does |
|---|---|
| **Dongle (default)** | D-Star uses a vocoder stick added in the list below. |
| **Software (Bruce Perens' implementation)** | D-Star decodes voice on your Mac's CPU using Bruce Perens' AMBE implementation. No stick is required for D-Star, and no serial port is opened. |

D-Star's codec (AMBE 3600×2400) is no longer covered by active patents, allowing
a software implementation. It has been verified against the DVSI AMBE-3000 chip
and uses well under 10% of one CPU core.

Although the software vocoder is **built into astar**, D-Star defaults to
**Dongle** until you select **Software**. astar never switches vocoders
automatically. If no sticks are added, the empty list offers **Use Software for
D-Star**. If a D-Star connection is refused because no trusted stick is
configured, the error offers **Use the Software Vocoder for D-Star** next to
**Open Vocoder Settings…**.

Builds compiled with `ASTAR_DSTAR_SOFT_AMBE=0` omit the software vocoder; in
those builds, **Software** is grayed out and the row notes that it is
unavailable (see [Building the engine](../build/engine.md)). If you move from a
build that includes the software vocoder to one that does not, the row turns
orange and D-Star connections are refused until you select **Dongle**.

**System Fusion, NXDN, and DMR** need a dongle. They use AMBE+2, which
remains covered by US patent 8,359,197 until 2028-05-20, so astar does not
include a software vocoder for these modes. Each row shows a lock and
**Dongle only** until a stick from your list below is plugged in. Then the
row turns to a green check mark and **Dongle found**. A stick that is plugged
in but not on your list does not count, because astar opens only the sticks
you have added.

**P25** shows **Software (IMBE)** with no picker. P25 full-rate voice (IMBE) is
decoded in software on your Mac; DVSI sticks do not support it. P25 is
receive-only and in testing; see [Listening to P25 reflectors](p25.md).

Your D-Star vocoder selection is stored in local preferences under
`vocoder.dstar` and is never included in an exported configuration.

## Why you have to add the stick

Vocoder sticks and many radio **CAT/PTT cables** use the same FTDI USB chip.
Over USB they report the same `0403:6015` vendor/product ID and the same
"FT230X Basic UART" product string, so USB enumeration alone cannot distinguish
a vocoder stick from a radio cable.

Opening a serial port on macOS asserts its DTR and RTS lines. On a cable wired
to a radio, asserting those lines can **key the transmitter**. Earlier builds of
astar probed every port matching that USB ID, which could briefly key a radio
connected through such a cable during a D-Star connect.

To prevent this, astar opens a vocoder port only if its **USB serial number** is
on the trusted list. When the list is empty, astar opens no vocoder ports and
hides D-Star, Fusion, NXDN, and DMR from the network picker. If a vocoder-class
USB device is connected while the list is empty, the call card shows a notice
with an **Add Vocoder…** button (click **×** to dismiss it if the device is a
radio cable). A connection refused for this reason displays *"No trusted
vocoder — add one in Settings → Vocoders"* with an **Open Vocoder Settings…**
button.

## Adding a stick

1. Plug in the vocoder stick.
2. Open **Settings** (the gear icon in the footer, or ⌘,) and go to
   **Vocoders**. Click **+** in the section header or **Add Vocoder…**.
3. The sheet lists currently attached vocoder-class USB devices by serial number
   and port. This step reads USB descriptors only and **opens no ports**.
   Sticks already on the list are omitted.
4. Select your stick, read the warning, and check **This is a vocoder stick,
   not a radio cable**. The checkbox clears whenever you select a different
   device.
5. Click **Check and Add**. astar opens only that port, holds DTR and RTS low
   before writing, queries the chip's product ID with a short timeout, and
   closes the port. This takes a few seconds.

The sheet reports the probe result:

| Result | What happens |
|---|---|
| **Vocoder added** (`AMBE3000` chip: DVstick 30, ThumbDV, DV3000) | The stick is added to the trusted list. D-Star, Fusion, NXDN, and DMR appear in the network picker while it is connected. |
| **DVstick 33 isn't supported yet** (`AMBE3003` chip) | Recognized, but **not** added because astar does not support it yet. See below. |
| **Not a supported vocoder** | The device responded with an unsupported product ID. Not added. |
| **Not a vocoder** | No vocoder response was received. The device may be a radio cable. Not added. |
| **Couldn't open the device** | The port could not be opened (for example, another app is using it). Nothing was written. |

!!! danger "Never add a radio cable"

    Only add a device you know is a vocoder stick. If you are unsure which
    `usbserial` port belongs to the stick, unplug the radio cable before adding
    the stick. Once a serial number is on the trusted list, astar opens it
    whenever you connect to D-Star, Fusion, NXDN, or DMR.

If no devices appear in the sheet, verify that the stick is plugged in and click
**Refresh**. Devices without a USB serial number cannot be added because astar
cannot reliably identify them.

## The list

Each trusted stick in the list displays:

* a **status dot**: green when connected, gray when unplugged;
* the **model**, **serial number**, and chip product ID;
* the current device path (**Connected · /dev/cu.usbserial-…**) or, when
  unplugged, when this Mac **last saw** it.

The list refreshes every few seconds while Settings is open, reading USB
descriptors without opening any ports.

**Removing a stick.** Click the trash button on a row, or right-click the row
and select **Remove**. astar stops opening the port immediately. An active
connection using the stick continues until you disconnect. To use the stick
again later, add it again.

## It stays on this Mac

The trusted list is stored in local preferences under `vocoder.trusted`. It is
**never included in an exported config**, regardless of which sections you
select, and importing a config never modifies it. Because a USB serial number
identifies a physical device on a specific machine, add your sticks separately
on each Mac.

## DVstick 30 and DVstick 33

| Stick | Chip | Status |
|---|---|---|
| **DVMEGA DVstick 30** | AMBE-3000 | Supported. |
| **ThumbDV / DV3000** | AMBE-3000 | Supported. |
| **DVMEGA DVstick 33** | AMBE-3003 (three channels) | Recognized, not supported yet. |

The AMBE-3003 is a three-channel chip with a different control protocol.
Support is planned; until then, use a DVstick 30 or ThumbDV.

## The `IAX_THUMBDV_PORT` pin

`IAX_THUMBDV_PORT` is a developer environment variable that restricts selection
to one specific port **among trusted sticks**. It cannot bypass the trusted
list: pinning a port whose serial number is not trusted is refused. See
[On-air safety](../about/safety.md).

## On astar-server

The node daemon stores the same list in `node.toml` under
`[vocoder] trusted_serials` and adds sticks via `astar-server vocoder add`. Its
D-Star vocoder setting is `[vocoder] dstar`. See
[Configuration](../server/configuration.md#vocoder-trusted-ambe-vocoder-sticks).
