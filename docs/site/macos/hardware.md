---
icon: lucide/cable
---

# Hardware

astar supports the **generic class of USB radio interfaces**: a serial line for push-to-talk paired with a USB audio device. The AllScan UCI150 (WCH CH343) is the reference device used during development, though nothing about it is hard-coded.

## USB radio interfaces

astar supports two serial backends. **The raw-USB backend is the default and requires no driver.**

=== "Raw USB backend (default)"

    Communicates with the device directly over USB. **No driver, no system extension, and no security approval required.** This is the default on a fresh install and the only path compatible with the App Store sandbox.

=== "tty backend (manual opt-in)"

    Uses a `/dev/cu.*` serial port instead. **There is no UI toggle for this backend.** It is intended for adapters that the raw-USB backend cannot claim, and must be enabled manually:

    ```bash
    defaults write com.aj7hr.astar serial.transport -int 0   # 0 = tty, 1 = raw USB
    ```

    On macOS, a CH34x-class adapter on the tty backend requires a third-party driver installed as a system extension:

    ```bash
    brew install --cask wch-ch34x-usb-serial-driver
    ```

    Approve the extension in **System Settings › Privacy & Security**. Once loaded, the port appears as `/dev/cu.wchusbserial*`.

    `wch-ch34x-usb-serial-driver` is published by WCH, not by astar. It covers all WCH adapters, including CH340/CH341 radio-programming cables, which still require it even though astar does not.

!!! tip "Default raw USB works for most setups"

    Raw USB is the default and works with the UCI150. Leave this setting unchanged unless you have an adapter that raw USB cannot claim.

## PTT wiring

Serial PTT uses two independent control lines:

| Line | Direction | What it is | UCI150 default |
|---|---|---|---|
| **Key line** | *input* (interface to astar) | Indicates the operator has pressed the PTT switch on the radio or mic. | **CTS** |
| **Radio line** | *output* (astar to interface) | Commands the interface to key the transmitter. | **RTS** |

Both lines are configurable (key line: CTS, DCD, DSR, RI; radio line: RTS, DTR), each has a polarity toggle, and debounce is configurable in milliseconds.

On the UCI150, set the **PTT DEST switch to CTS** so operator key presses arrive on the expected line.

### First-time UCI150 checklist

If you don't have one yet, AllScan's [UCI145 and UCI150 page](https://allscan.info/products/uci145-uci150/) describes it, and its [products page](https://allscan.info/products/#ordering) explains how to order one. When you order, say which microphone you'll use, because the UCI150 comes with an adapter board for it.

1. On the UCI150, set the **PTT DEST switch to CTS**.
2. Plug the interface into your Mac.
3. Enable serial PTT in astar's serial settings and leave the transport set to **raw USB**.

No driver, reboot, or system extension is required.

If astar reports no device, check the USB cable and the PTT DEST switch first. The error *no `/dev/cu.wchusbserial*` port found* only occurs on the tty backend; if you see it, switch the transport back to raw USB or install the WCH driver above.

!!! info "Serial I/O never hangs the UI"

    All serial I/O runs on a worker thread inside the engine. A stalled USB transfer surfaces as a *serial device error* and disables the device without freezing the UI.

## Bluetooth PTT buttons

astar on macOS supports push-to-talk from the button on one Bluetooth speaker-mic:

| Device | Advertises as | Button | Mic and speaker |
|---|---|---|---|
| **Inrico B02PTT** | `B02PTT-` and a unit number | Bluetooth LE, no pairing | Classic Bluetooth (HFP), paired in System Settings |

See [Bluetooth PTT button](bluetooth-ptt.md) for setup, status chips, and disconnect behavior.

* **One PTT device per config.** Each config uses none, a USB radio interface, or the Bluetooth button. Selecting the Bluetooth button closes that config's serial interface so the two cannot key simultaneously.
* **Two independent links.** The button works without pairing the audio, and the audio works without enabling the button.
* **Known devices only.** astar does not allow typing arbitrary Bluetooth services or characteristics, preventing a mistyped UUID on another device from keying a transmitter. Adding a new device requires a listen-only capture of its button messages, an entry in the engine's device table, and tests based on that capture.
* **No battery reading.** Reading the B02PTT's battery level requires pairing the button link; astar displays signal strength instead.

## Digital voice

**System Fusion, NXDN, and DMR require a vocoder stick. D-Star uses a stick by default**, or the built-in software vocoder if selected. Add your stick once in **Settings → Hardware** (see [Vocoder sticks](#vocoder-sticks) below); supported networks then appear in the network picker while the stick is connected and disappear when it is unplugged. Which vocoder each mode uses is on the [Vocoders](vocoders.md) page.

### Why the hardware is required

These modes use DVSI's AMBE voice codec. A vocoder dongle runs the codec on a dedicated chip rather than in software.

D-Star uses the older **AMBE 3600×2400**, whose patents have expired. astar includes a **software vocoder for D-Star** (Bruce Perens' implementation), selectable in [Settings → Vocoders](vocoders.md#which-vocoder-each-mode-uses). D-Star uses the software vocoder only when explicitly selected.

System Fusion, NXDN, and DMR use **AMBE+2**, covered by US patent 8,359,197 until 2028-05-20. These modes require a hardware dongle; astar has no software vocoder for them.

This applies only to AMBE modes. **M17** uses Codec 2 (free software) and **AllStarLink** uses G.711; neither requires a dongle.

For the full patent record, see **[The patent landscape](https://rcludwick.github.io/how-ambe-works/16-patents/)** in [How AMBE Works](https://rcludwick.github.io/how-ambe-works/), which covers the codec from sinusoids to the D-Star frame and lists expired and active patents (a summary of the public record, not legal advice).

### Where to get one

| Dongle | |
|---|---|
| **[DVMEGA DVstick 30](https://www.gigaparts.com/dvmega-dvstick-30.html)** | AMBE+2 on a USB stick, sold by GigaParts. Also on the [manufacturer's page](https://www.dvmega.nl/dvstick30/). Used with astar. |
| **ThumbDV / DV3000** | Equivalent USB stick from NW Digital Radio. Used with astar. |
| **DVMEGA DVstick 33** | A three-channel AMBE-3003 on a USB stick. Supported: astar drives each channel as a vocoder of its own. See [Vocoders](vocoders.md#dvstick-30-and-dvstick-33). |
| **xombe stick** | A Raspberry Pi Pico 2 flashed with free firmware that behaves like an AMBE-3000. Supported, with the caveats [below](#a-xombe-stick). |

The DVstick 30 and the ThumbDV are tested with astar. The DVstick 33 is tested against a simulated chip, and has not yet been checked on a real stick. D-Star was first verified live on a ThumbDV against the KC-Wide XLX458 reflector, and the DVstick 30 is used for day-to-day development.

!!! note "Why both work, and what would not"

    astar lists a stick for addition when it presents the FTDI USB ID **`0x0403:0x6015`** (FT230X), or when it is a xombe stick (see [below](#a-xombe-stick)), and opens only sticks whose USB serial number you have added in [Settings → Hardware](#adding-a-stick). The DVSI sticks above use the FTDI chip. Sticks built around any other USB-serial chip are not supported.

    Matching the USB ID alone is unsafe because many radio CAT/PTT cables use the same FT230X chip, and opening one can key a transmitter. Requiring explicit per-serial registration prevents accidental keying.

### A xombe stick

A **xombe stick** is a Raspberry Pi Pico 2 (a small, inexpensive microcontroller board) flashed with x0rro's free *xombe-stick* firmware. The firmware answers the same serial commands a DVstick 30 does, so astar treats it as a stick of its own kind. astar does not ship, fetch or build that firmware: you flash it yourself.

This is how it divides up. astar sends the stick packets of voice data. The voice coding itself, AMBE+2 included, happens in the stick's own firmware, which you chose to flash. astar has no AMBE+2 code of its own.

!!! warning "Patents"

    The firmware's own README says: "patents covering methods used in this code may still be in force in some jurisdictions. if that applies to you, get a license from the patent holder before using it." Whether that applies to you is your call.

astar supports two builds of the firmware:

| Build | How the Mac sees it |
|---|---|
| `dv3k` | A USB serial device from Raspberry Pi (`2e8a:0009`), manufacturer `x0rro`, product `xombe-stick` (macOS spells it `xombe_stick`). |
| `dv3k_ftdi` | The same board pretending to be an FTDI chip (`0403:6001`), manufacturer `x0rro`, product `USB-3000` or `USB-3003`. |

astar recognises a xombe stick only when the identity *and* the manufacturer *and* the product all match. A plain FTDI cable never counts.

Each build comes as a **3000** (one vocoder, like a DVstick 30) or a **3003** (three, like a DVstick 33). astar drives a xombe 3000 in every mode. The **3003 builds are recognised but refused for now**: adding one fails with a message that astar does not support it yet.

!!! danger "Never open a xombe stick at 1200 baud"

    Setting a serial port to 1200 baud is the standard signal that tells a Pico to restart into its bootloader. Do not set a xombe stick's port to 1200 baud in any other program. astar refuses to do it. Nothing is damaged: the stick just stops answering until you unplug it and plug it back in.

### Which modes this covers

| Mode | Dongle | Status |
|---|---|---|
| **D-Star** | by default; optional with the software vocoder | Works. XLX/XRF reflectors over DExtra. |
| **DMR** | required | Receive only. Link a talkgroup and timeslot on one network's master and hear it; astar has no DMR transmit path yet. |
| **YSF** | required | Works. YSF reflectors, receive and transmit. |
| **NXDN** | required | Receive only. Link a talkgroup on an NXDNReflector and hear it; astar has no NXDN transmit path yet. |
| **M17** | not needed | Works. Codec 2, built in. |
| **AllStarLink** | not needed | Works. |

Detection is hotplug rather than checked only at launch, so unplugging a trusted dongle mid-session removes its networks from the picker. If you are building from the Rust crates directly, see [A vocoder dongle](../build/prerequisites.md#a-vocoder-dongle-only-for-d-star) for which builds include D-Star.

!!! danger "astar opens only the dongles you added"

    astar opens a vocoder port only when its USB serial number is listed in [Settings → Hardware](#adding-a-stick). `IAX_THUMBDV_PORT` only **narrows** selection among trusted dongles and cannot direct astar to open an unlisted serial port. Opening a USB radio interface's tty asserts RTS, which keys a transmitter. See [On-air safety](../about/safety.md).

## Vocoder sticks

Everything about your sticks lives in **Settings → Hardware**: which ones astar may open, which one it uses, and whether each is plugged in. This part explains each piece. [Vocoders](vocoders.md) covers which vocoder each mode uses.

### Adding a stick

1. Plug in the vocoder stick.
2. Open **Settings** (the gear icon in the footer, or ⌘,) and go to
   **Hardware**. Click **+** in the section header or **Add Vocoder…**.
3. The sheet lists currently attached vocoder-class USB devices by serial number
   and port. This step reads USB descriptors only and **opens no ports**.
   Sticks already on the list are omitted.
4. Select your stick, read the warning, and check **This is a vocoder stick,
   not a radio cable**. The checkbox clears whenever you select a different
   device.
5. Click **Check and Add**. astar opens only that port, holds DTR and RTS low
   before writing, queries the chip's product ID with a short timeout, and
   closes the port. It asks first at 921 600 baud, the speed a DVstick 33
   runs at, and only if nothing answers there does it ask at a DVstick 30's
   speeds (see [Vocoders](vocoders.md#dvstick-30-and-dvstick-33) for why the order matters).
   This takes a few seconds.

The sheet reports the probe result:

| Result | What happens |
|---|---|
| **Vocoder added** (`AMBE3000` chip: DVstick 30, ThumbDV, DV3000) | The stick is added to the trusted list. D-Star, Fusion, NXDN, and DMR appear in the network picker while it is connected. |
| **Vocoder added** (a xombe 3000) | The stick is added as a *xombe stick (AMBE-3000R emulation)* and works like a DVstick 30. |
| **This is a xombe stick (AMBE-3003 emulation), which astar does not support yet** | A xombe 3003 answered. Recognised, but **not** added. |
| **DVstick 33 added** (`AMBE3003` chip) | The stick is added to the trusted list as *DVstick 33 / AMBE-3003*, and the sheet notes that it has three vocoder channels. The networks appear as for any other stick. |
| **This vocoder chip isn't supported** | Another DVSI chip answered (for example an AMBE-4020). Recognized, but **not** added, because astar cannot drive it. |
| **Not a supported vocoder** | The device responded with a product ID that is not an AMBE chip. Not added. |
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

### The list

Each trusted stick in the list displays:

* a **status dot**: green when connected, gray when unplugged;
* the **model** (DVstick 30, xombe stick and so on), **serial number**, and chip product ID; a DVstick 33 also carries a **3 channels** badge; the stick astar will use first carries an **In use** badge;
* the current device path (**Connected · /dev/cu.usbserial-…**) or, when
  unplugged, when this Mac **last saw** it.

The list refreshes every few seconds while Settings is open, reading USB
descriptors without opening any ports.

**Removing a stick.** Click the trash button on a row, or right-click the row
and select **Remove**. astar stops opening the port immediately. An active
connection using the stick continues until you disconnect. To use the stick
again later, add it again.

### Choosing which stick to use

With one stick plugged in, there is nothing to choose. With several, the **Stick** picker at the top of the list decides:

* **Automatic** (the default) tries the sticks that astar supports in this order: DVstick 30 or ThumbDV, then xombe 3000, then DVstick 33, then xombe 3003 (last in line, and skipped while astar cannot drive it). Two sticks of the same kind go by serial number, lowest first. The list shows an **In use** badge on the one astar will open first.
* **One stick** by name: astar opens only that stick. If it is busy, astar does not borrow another one.

If the stick you chose is unplugged, or is one astar cannot drive, astar uses Automatic and says so in the Hardware settings, for example *The chosen stick … is not plugged in, so astar is using Automatic.* or *The chosen stick … is a xombe stick (AMBE-3003 emulation), which astar does not support yet, so astar is using Automatic.* Your choice is kept, so plugging the stick back in brings it back into use.

`IAX_THUMBDV_PORT`, a developer environment variable, can only narrow the scan to one port among trusted sticks. It never adds one.

### It stays on this Mac

The trusted list is stored in local preferences under `vocoder.trusted`, and the **Stick** choice under `vocoder.stick`. Neither
is included in an exported config, regardless of which sections you
select, and importing a config never modifies it. Because a USB serial number
identifies a physical device on a specific machine, add your sticks separately
on each Mac.

## Audio devices

Select input and output devices in Quick settings or full Settings. The UCI150 and similar interfaces appear as standard USB audio devices. astar stores microphone characterizations and per-profile gains so a headset and a radio interface can keep independent levels.

### "Speaker stopped" and "Microphone stopped"

Some devices change audio format mid-call. For example, a Bluetooth headset plays at 44.1 kHz stereo until its microphone activates, then switches to 16 kHz mono hands-free mode, and switches back when the microphone closes. astar detects the change and reopens the stream automatically so the call continues. If reopening fails within about a second (typically because the device was unplugged or powered off), the main window displays a notice under the dial card, such as **Speaker stopped: B02PTT-6522**. The call stays connected without audio on that side. Reconnect the device, hang up, and call again to reopen it.

### Monitor speaker

When the Mac's main output is routed to a USB radio interface, audio goes directly into the radio rather than a room speaker. The **monitor** plays a second copy of that output on another device (such as the Mac's speakers or headphones) so you can hear what is sent to the radio.

**Turn it on in Quick settings.** Open **Quick settings** → **Speaker**. Under **Out** and **Vol**, set the **Monitor** menu (default **Off**) to a second device. Playback starts immediately, even mid-call. Choose **Off** to stop. The selection saves to the active config.

**Turn it on in a config.** Each config card in Settings → Configs includes a **Monitor** row beneath **Output**. Each config stores its own monitor, so a radio-interface config can monitor on Mac speakers while a headset config leaves it off. See [Configs](configs.md).

**Set monitor volume.** Once a monitor device is selected, a **Volume** slider (0 to 400%) appears beneath the menu, independent of the main output **Vol**. In Quick settings, click **Save changes** to persist the volume to the config.

**Mute from call controls.** While a monitor is active, a speaker button appears in the call controls between the packet capture button and **Disconnect**. Click it to mute or unmute the monitor; a gray **Muted** tag appears beside the Monitor menu while muted. Muting is per-session and resets to unmuted on restart.

**What you hear.** The monitor plays the same audio as the main output (incoming station audio and astar playback), excluding your own microphone. Because it plays through a second audio device, it can trail the main output by up to ~150 ms.

**Status messages:**

* **Monitor turned off: it was the same device as the output.** The monitor cannot use the same device as the main output. If you switch **Out** to the current monitor device, astar sets the monitor to **Off** and displays this message. Select a different device to re-enable monitoring.
* **Monitor unavailable** (with reason). A red triangle appears beside the menu if the monitor device cannot be opened (for example, when unplugged or turned off). Main output playback continues, and monitoring resumes automatically when the device returns.

!!! note
    On AllStarLink (IAX2) calls, the monitor can keep its audio device open after hangup, playing silence and preventing a Bluetooth or USB speaker from sleeping. Select **Off** to release the device. This is tracked on the backlog as `astar-monitor-idle-close`.

## Next steps

* [Using astar](usage.md) — day-to-day operating.
