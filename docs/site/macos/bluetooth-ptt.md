---
icon: lucide/bluetooth
---

# Bluetooth PTT button

astar on macOS supports push-to-talk from two Bluetooth buttons:

| Button | What it is | Advertises as |
|---|---|---|
| **Inrico B02PTT** | A speaker-mic: a PTT button with its own microphone and speaker | `B02PTT-` and a unit number |
| **Pryme PTT-Z** | A small PTT button with no audio; your mic and speaker stay as they are | `PTT-Z` |

Press to transmit and release to stop, matching the Spacebar. The on-screen button, Spacebar, and VOX remain active alongside it. This page uses the B02PTT in its examples; everything works the same with the Pryme, except that the status chip and banners say "PTT-Z", and the Pryme has no mic or speaker to set up.

!!! danger "The button keys a real transmitter"

    During an answered call, pressing the button puts you on the air. Read [On-air safety](../about/safety.md) first, especially [How keying is limited](../about/safety.md#how-keying-is-limited).

!!! info "macOS only"

    The Windows/Linux client is paused and does not support Bluetooth PTT. astar-server also does not support it: the server node has no Bluetooth adapter, and speaker-mic audio belongs to the operating workstation.

## Two links: the button and the audio

The Pryme PTT-Z uses only the first of these links: it has no audio.

The B02PTT connects to your Mac over two separate Bluetooth links:

| Link | Carries | Pairing |
|---|---|---|
| **Bluetooth LE** | The PTT button: one message on press, one on release | None. astar subscribes only to the button |
| **Classic Bluetooth (HFP)** | The mic and speaker | In System Settings → Bluetooth, like any headset |

The two links are independent. The button works without pairing audio, and the audio works without enabling the button. astar never sends commands to the device; it only listens for button events and reads link signal strength.

## Set it up

1. Power on the B02PTT and keep it near your Mac.
2. Open **Quick settings**, and in the **Station** card set **PTT** to **Inrico B02PTT** (or **Pryme PTT-Z**). This saves to the active config immediately.
3. macOS prompts for Bluetooth permission at this step (and never asks users who do not select a Bluetooth button):

    > astar reads the push-to-talk button on your Bluetooth speaker-mic. It never sends commands to the device.

4. astar scans ("Searching…"), connects to the button, and prompts you to confirm ownership:

    > Press the button once to confirm it's yours.

    Press the button once. The status updates to "Confirmed on this Mac", then displays the signal reading (for example, "B02PTT · strong").

The button cannot key transmit until you complete this confirmation press.

**System Default** cannot use a PTT device. Its PTT row displays **None** (grayed out) with the caption "Add a config in Settings → Audio configs to choose a PTT device." To use the B02PTT, create a config with **+** on the Audio configs header in Settings, switch to it, and select the B02PTT there.

### One PTT device per config

| PTT | What keys |
|---|---|
| **None** | On-screen button and Space only |
| **AllScan UCI150** | The UCI150's PTT line, with its serial wiring |
| **Custom serial** | Another USB radio interface, with the serial wiring you set |
| **Inrico B02PTT** | The B02PTT's button |
| **Pryme PTT-Z** | The Pryme's button |

VOX is not listed because it is software-based; VOX, the on-screen button, and Space work with any PTT selection.

Each config supports one PTT device. Selecting the B02PTT closes that config's USB radio interface so a handset switch and the Bluetooth button cannot key simultaneously. Switching back to AllScan UCI150 or Custom serial restores your saved serial wiring and detaches the button. To switch between a desk rig and the speaker-mic, create two configs; switching away from a B02PTT config mid-transmission stops the transmission.

The same PTT selection and settings are available on each config's card in Settings → **Audio configs**.

### The confirm press is per Mac

Confirmation is bound to the per-Mac identifier macOS assigns to that specific unit, not its advertised name. Another B02PTT, even with the same advertised name, is treated as a new device and requires its own confirmation press. astar never auto-confirms a device.

Confirmations are stored in local Mac preferences and are never exported. To remove a confirmation, open the config's card in Settings, expand **Advanced**, and click **Forget this button**. The config remains set to Inrico B02PTT, but the button cannot key until confirmed again.

### Imported configs

A config using the B02PTT exports like any other config (see [Audio configs, backup and transfer](configs.md)), excluding its confirmation. On the receiving Mac, it arrives unconfirmed: its PTT row shows **Set up the B02PTT on this Mac**, and astar does not scan or request Bluetooth permission until you click it.

## Mic and speaker

This section is for the B02PTT. The Pryme PTT-Z has no mic or speaker, so astar offers no audio helper for it; pick your mic and speaker as usual.

To use the B02PTT's microphone and speaker, pair it in System Settings → Bluetooth. Once macOS lists its audio devices, Quick settings shows **Use B02PTT-6522 for mic and speaker** (with your unit's number), which assigns both pickers and saves them to the config. Before pairing, astar displays:

> Pair B02PTT-6522 in Bluetooth settings to use its mic and speaker. The button already works.

Audio uses a standard Bluetooth headset link, with the same caveats noted in [First run](first-run.md#things-worth-knowing-early): playback quality drops while the microphone is active, and VOX requires a longer Hang Timeout than on USB.

## Self-test and status

Each config's card in Settings includes a **PTT self-test**. It prompts "Press and hold the PTT button." and displays "Button press detected." with a checkmark while held. The self-test never transmits; its caption reads: "During a call, pressing it transmits."

The card also shows the full connection status:

| Status | Means |
|---|---|
| Ready · signal strong | Connected and confirmed (also "fair" and "weak") |
| Searching… / Connecting… | Connecting |
| Press the button once to confirm it's yours. | Connected, not yet confirmed on this Mac |
| Reconnecting… | Link dropped; astar reconnects automatically, and if the button was released, the next press keys |
| Bluetooth is off | Enable Bluetooth via **Bluetooth Settings…** |
| Bluetooth access is off for astar | Grant permission via **Open Privacy & Security…** |
| This Mac has no Bluetooth LE | Hardware does not support Bluetooth LE |
| Not a supported PTT button | A device with the button's name does not expose the expected button service; astar disconnects |
| Press ignored: release and press again | The button was held when the link dropped, when it reconnected, or when a forced stop or refused press occurred. Release and press again |

**Advanced** displays the model, Bluetooth service and characteristic UUIDs, this Mac's device identifier, the latest signal reading in dBm, and **Forget this button**.

## The status chip

When a config's PTT is set to the B02PTT, a status chip appears on the dial page and call card. Its glyph fills when the button is pressed while astar is not transmitting, making refused presses visible.

| Chip | Means |
|---|---|
| B02PTT · strong | Connected, signal −65 dBm or better |
| B02PTT · fair | Signal −65 to −80 dBm |
| B02PTT · weak | Signal below −80 dBm; move closer before transmitting |
| B02PTT · connected | Connected, no signal reading yet |
| B02PTT · searching… / B02PTT · connecting… | Not connected yet |
| B02PTT · not confirmed | Confirm the button in setup first |
| B02PTT · reconnecting… | Link dropped (orange) |
| B02PTT · Bluetooth off / B02PTT · no Bluetooth access / B02PTT · Bluetooth unavailable | See the status table above (orange) |
| B02PTT · not supported | Unsupported device (orange) |
| B02PTT · release to arm | Release the button, then press again (orange) |
| B02PTT · won't transmit | Listen-only is enabled, or the network is receive-only |

Battery level is not shown because reading it requires pairing the button link; the chip displays signal strength instead.

## On a call

Press to transmit, release to stop. The PTT button reads **ON AIR**, the menu-bar icon turns red, and VoiceOver announces "Transmitting", matching Spacebar behavior. With VOX enabled, the non-clickable VOX indicator replaces the PTT button and reads "ON AIR (VOX)" during any transmission, including B02PTT transmissions.

The button keys only during an answered call. Pressing it while idle or dialing has no effect, and holding it through call answer does not key on connect (release and press again). It never keys when listen-only is enabled or on receive-only networks.

### With Space, the on-screen button and VOX

All keying sources combine: astar stays on air while any source is active. VOX dropping or releasing Space does not end a transmission while the B02PTT button remains held.

The on-screen PTT button and Space also act as a **stop**. Clicking the button or pressing Space while the B02PTT (or VOX) holds transmit stops the transmission immediately. While active, VoiceOver gives the PTT button the hint "Stop transmitting". The B02PTT must then be released before it can key again.

When VOX is enabled, the VOX indicator replaces the PTT button and has no click or VoiceOver action. Use Space (with the astar window focused) or enable **TX disabled — listening only** to stop transmitting.

## Forced stops and release to re-arm

When astar ends a transmission automatically, an orange banner explains the cause and VoiceOver reads it aloud. The banner clears after 8 seconds or on the next clean press. No macOS notification is posted.

| Cause | How fast | Banner |
|---|---|---|
| Link dropped (out of range, battery removed) | Within ~2.5 seconds | Transmit stopped: B02PTT disconnected. Release the button, then press again. |
| Bluetooth switched off | Immediately | Transmit stopped: Bluetooth turned off. Release the button, then press again. |
| Mac went to sleep | Immediately | Transmit stopped: the Mac went to sleep. Release the button, then press again. |
| astar stopped responding | Within 1.5 seconds | Transmit stopped: astar stopped responding. Release the button, then press again. |
| Unexpected button payload | Immediately | Transmit stopped: B02PTT sent a value astar doesn't recognize. Release the button, then press again. |
| Transmit timeout | 2 minutes on air by default | Transmit stopped after 2 minutes. Release to talk again. |

**Release to re-arm.** After any forced stop, you must release the button before it can key again. Reconnecting never keys automatically: after the Mac wakes, the chip displays "B02PTT · reconnecting…" and then the signal reading, and the next transmission requires a fresh press.

If the button was **released** when the link dropped (sleep, Bluetooth off, or out of range between transmissions), astar reconnects to Ready and the next press keys normally. If the button was **held** when the link dropped or restored, the chip shows "B02PTT · release to arm" until you let go.

"astar stopped responding" works because the engine, rather than the UI app, holds transmit. While the button is held, the app renews a 1.5-second lease with the engine every 250 ms; if the app hangs, renewals stop and the engine unkeys automatically. The [transmit timeout](../about/safety.md#the-transmit-time-out) is enforced in the same way across all keying methods.

## The button link is not authenticated

The B02PTT button link uses unencrypted, unpaired Bluetooth LE, and macOS provides no API to require pairing or encryption for it. In principle, a nearby device spoofing your confirmed button could send a press event.

Its impact is bounded: it can key only during an answered call, only when listen-only is off, and only on networks that support transmit. It opens your own microphone on the air; it cannot inject audio, change your connection, or key while astar is idle. Pressing the on-screen button or Space (Space only when VOX is enabled), or hitting the transmit timeout, ends that transmission, though a spoofing device could send a release and press again. To block it persistently, enable **TX disabled — listening only**, set the config's PTT to **None**, or click **Forget this button**. Ending the call stops it only for that call.

Unexpected keying is visible in the UI: the menu-bar icon turns red, the PTT button reads **ON AIR** (or the VOX indicator reads "ON AIR (VOX)"), and VoiceOver announces "Transmitting". If this occurs unexpectedly, click the on-screen button (or press Space when VOX is enabled) or enable **TX disabled — listening only**, then leave listen-only on or set PTT to **None** until you identify the cause.
