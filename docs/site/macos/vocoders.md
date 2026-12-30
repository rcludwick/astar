---
icon: lucide/cpu
---

# Vocoders (DVstick / ThumbDV)

D-Star, System Fusion, NXDN, and DMR encode voice with AMBE, which astar
decodes using a USB **vocoder stick** (a DVMEGA DVstick 30 or DVstick 33, a
ThumbDV / DV3000, or a xombe stick). A xombe stick is trusted when Settings → Hardware (or the setup wizard's dongle page) sees it plugged in; any other stick needs one
click on **Use This Stick** in **Settings → Hardware** before astar will use it. P25 uses a software vocoder and requires no stick. D-Star can also use
astar's built-in **software vocoder**. This page covers which vocoder each mode
uses, why most sticks must be trusted with a click, and which stick models astar can
drive. [Hardware](hardware.md#vocoder-sticks) covers using, removing and
choosing a stick.

## Which vocoder each mode uses

The top of **Settings → Vocoders** lists one row per mode.

**D-Star** provides a picker with two options:

| Choice | What it does |
|---|---|
| **Dongle (default)** | D-Star uses a vocoder stick trusted in the list below. |
| **Software (Bruce Perens' implementation)** | D-Star decodes voice on your Mac's CPU using Bruce Perens' AMBE implementation. No stick is required for D-Star, and no serial port is opened. |

D-Star's codec (AMBE 3600×2400) is no longer covered by active patents, allowing
a software implementation. It has been verified against the DVSI AMBE-3000 chip
and uses well under 10% of one CPU core.

Although the software vocoder is **built into astar**, D-Star defaults to
**Dongle** until you select **Software**. astar never switches vocoders
automatically. If no sticks are added, the empty list offers **Use Software for
D-Star**. If a D-Star connection is refused because no trusted stick is
configured, the error offers **Use the Software Vocoder for D-Star** next to
**Open Hardware Settings…**.

Builds compiled with `ASTAR_DSTAR_SOFT_AMBE=0` omit the software vocoder; in
those builds, **Software** is grayed out and the row notes that it is
unavailable (see [Building the engine](../build/engine.md)). If you move from a
build that includes the software vocoder to one that does not, the row turns
orange and D-Star connections are refused until you select **Dongle**.

Your D-Star vocoder selection is stored in local preferences under
`vocoder.dstar` and is never included in an exported configuration.

**System Fusion, NXDN, and DMR** need a stick. They use AMBE+2, which
remains covered by US patent 8,359,197 until 2028-05-20, so astar has no
software vocoder for these modes. Each row shows a lock and
**Dongle only** (the label in the app) until a stick from your list below is plugged in. Then the
row turns to a green check mark and **Dongle found**. A stick that is plugged
in but not on your list does not count, because astar opens only the sticks
you have added.

**P25** shows **Software (IMBE)** with no picker. P25 full-rate voice (IMBE) is
decoded in software on your Mac; DVSI sticks do not support it. P25 is
receive-only and in testing; see [Listening to P25 reflectors](p25.md).

## M17

M17 voice uses **Codec 2**, a speech codec (a program that squeezes a voice
into a few thousand bits per second and turns it back into sound). M17 sends it
at 3200 bits per second. Unlike AMBE, Codec 2 is open, so no stick is involved.
The **M17** row has a picker with two choices:

| Choice | What it does |
|---|---|
| **astar Codec 2 (default)** | M17 uses Codec 2 code written inside astar itself. It is part of every astar build and needs nothing installed. |
| **Codec 2 reference (LGPL)** | M17 uses the original Codec 2 library, the reference implementation. It needs either a copy of `libcodec2` installed on your Mac, or an astar build that links the reference in. |

Both choices send and read the same frames, so a station on either one is heard
by every M17 radio and reflector, and hears them. The choice only decides which
code does the work on your Mac. Nothing switches by itself, and a change applies
to the next M17 connection; a link that is already up keeps the codec it opened.

An M17 stream can also carry data, voice mixed with data, or encrypted voice.
astar can't turn any of those into speech, so it stays silent and shows only the
callsign of the station sending. You hear plain 3200 bit/s voice, which is what
M17 calls normally use. `astar-server`'s M17 monitor follows the same rule.

If the reference can't be opened on your Mac, its line in the list is grayed out and a
line under the row says so. If you had chosen the reference earlier (on a build
or Mac that had it), the row keeps showing your choice and turns orange, and M17
is **hidden from the network list** until you choose **astar Codec 2**. It is
hidden, with the reason shown in this row, rather than left to run silent, and
astar never swaps the choice behind your back.

Like the D-Star choice, it is stored in local preferences under `vocoder.m17`
(`astar` or `codec2`; absent means `astar`) and is never included in an exported
configuration, because whether the reference exists depends on the Mac. For
`astar-server`, the same choice is `[vocoder] m17` in `node.toml`.

## Why you have to click Use This Stick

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
with an **Open Hardware Settings…** button (click **×** to dismiss it if the
device is a radio cable). A connection refused for this reason displays *"No trusted
vocoder — add one in Settings → Hardware"* with an **Open Hardware Settings…**
button.

## Using, listing and choosing sticks

Using a stick, the list of sticks, the **Stick** picker and the rule that the
list stays on this Mac all live on the [Hardware](hardware.md#vocoder-sticks)
page, under **Settings → Hardware**.

## DVstick 30 and DVstick 33

| Stick | Chip | Status |
|---|---|---|
| **DVMEGA DVstick 30** | AMBE-3000 | Supported. |
| **ThumbDV / DV3000** | AMBE-3000 | Supported. |
| **DVMEGA DVstick 33** | AMBE-3003 (three channels) | Supported. |
| **xombe 3000** | AMBE-3000 emulated on a Raspberry Pi Pico 2 | Supported, in every mode (see [Hardware](hardware.md#a-xombe-stick)). |
| **xombe 3003** | AMBE-3003 emulated on a Raspberry Pi Pico 2 | Recognised, **not supported yet**: astar will not add it or use it. |

The AMBE-3003 is three AMBE-3000 vocoders behind one USB port, and astar
drives each of the three as a vocoder channel of its own. A D-Star, Fusion,
NXDN or DMR call takes the first free channel. The app runs one such call at
a time, so today one channel is busy and the other two wait for a later
feature that runs several modes at once. When a DVstick 30 (or ThumbDV) and
a DVstick 33 are both plugged in, astar uses the DVstick 30 first: on
**Automatic**, astar tries a DVstick 30 or ThumbDV, then a xombe 3000, then
a DVstick 33. To use the DVstick 33 anyway, choose it in the **Stick** picker
in **Settings → Hardware**; astar then uses only that stick, and while all
three of its channels are busy it does not borrow another one.

A DVstick 33 is driven differently from a DVstick 30, which is why trusting it
through **Settings → Hardware** matters:

* it runs at 921 600 baud, twice a DVstick 30's speed, and starts up ignoring
  anything sent without a parity check, so astar resets it and turns that
  check off when it opens it;
* astar switches on RTS/CTS flow control only after the chip has answered as
  an AMBE-3003, and only for a stick that was trusted as one. DTR stays low;
* astar never sends it anything at a slower speed. Bytes sent at half its
  speed can look like a serial *break* to it, and a break makes a DVstick 33
  stop answering until it is unplugged and plugged back in. That is why
  using a stick asks at 921 600 baud first.

Each channel keeps one frame of each kind in flight, against four on a
DVstick 30, because the chip stalls when its three channels together have
more than three encodes and three decodes outstanding. One channel manages
about 66 round trips a second with all three busy; real time needs 50. That
is enough, but with less to spare than a DVstick 30. If the audio of a call
on a DVstick 33 breaks up, try a DVstick 30.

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
