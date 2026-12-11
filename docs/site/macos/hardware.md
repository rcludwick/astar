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

**System Fusion, NXDN, and DMR require a hardware vocoder dongle. D-Star uses a dongle by default**, or the built-in software vocoder if selected. Add your dongle once in **Settings → Vocoders** (see [Vocoders](vocoders.md)); supported networks then appear in the network picker while the dongle is connected and disappear when it is unplugged.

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

Both dongles are tested with astar. D-Star was first verified live on a ThumbDV against the KC-Wide XLX458 reflector, and the DVstick 30 is used for day-to-day development.

!!! note "Why both work, and what would not"

    astar lists a dongle for addition when it presents the FTDI USB ID **`0x0403:0x6015`** (FT230X), and opens only dongles whose USB serial number you have added in [Settings → Vocoders](vocoders.md). Both dongles above use that chip. Dongles built around a different USB-serial chip are not supported.

    Matching the USB ID alone is unsafe because many radio CAT/PTT cables use the same FT230X chip, and opening one can key a transmitter. Requiring explicit per-serial registration prevents accidental keying.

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

    astar opens a vocoder port only when its USB serial number is listed in [Settings → Vocoders](vocoders.md). `IAX_THUMBDV_PORT` only **narrows** selection among trusted dongles and cannot direct astar to open an unlisted serial port. Opening a USB radio interface's tty asserts RTS, which keys a transmitter. See [On-air safety](../about/safety.md).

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
