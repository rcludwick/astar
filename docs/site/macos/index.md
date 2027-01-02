---
icon: lucide/monitor
---

# The macOS app

astar on macOS is a **menu-bar app** that also appears in the Dock and Cmd-Tab
by default. After launch, a six-spoke rainbow asterisk appears in the menu bar.
Left-click it to open the dial popover, which contains the main controls and a
link to Settings.

To run without a Dock icon, right-click the menu-bar icon and uncheck **Show in
Dock**. The change applies immediately and persists across launches.

<figure markdown="span">
  ![The astar window on macOS: connected to a node, with live TX and RX meters, the levels graph, the 3D spectrum, and the DTMF dialpad open](../images/macos-app-3d.png){ width="364" }
  <figcaption>Connected, receiving, with the 3D spectrum and dialpad open. The gear at the top right opens Settings.</figcaption>
</figure>

[Download astar.dmg](https://github.com/rcludwick/astar/releases/latest){ .md-button .md-button--primary }
[First run walkthrough](first-run.md){ .md-button }

!!! info "Requirements"

    Requires macOS **14 (Sonoma) or later** (set in `apps/macos/project.yml`
    and AstarCore's `Package.swift`; the app's models use the Observation
    framework, which needs macOS 14). The last release for macOS 13 is
    0.1.27-beta. Building from source requires full Xcode; see
    [Build from source](../build/macos-app.md).

## Popover controls

* **Network picker** — AllStarLink, M17, EchoLink, and digital-voice networks
  when their hardware or vocoder requirements are met.
* **Dial field** — node number, address, reflector, or callsign, with
  [favorites and recents](favorites.md) across all networks.
* **Connect / Disconnect** — call state and round-trip time.
* **Push to talk** — UI press-and-hold, USB radio interface hardware PTT,
  Inrico B02PTT Bluetooth speaker-mic button, or VOX. Inputs combine, with a
  transmit timeout (2 minutes by default). Includes a *TX disabled — listening
  only* mode to prevent keying.
* **Dialpad** — sends DTMF commands to the remote node.
* **Quick settings** — active config's PTT hardware, input/output devices,
  gains, VOX threshold and hang time, codec, and talk timer.
* **Level meters and spectrum** — live TX and RX levels, and which pitches are
  in the sound, now (2D) or over the last few seconds (3D). See
  [The call spectrum](spectrum.md).
* **Record** — saves the call to an audio file. See [Recording](recording.md).
* **SSTV picture card** — displays incoming SSTV images on AllStarLink or
  EchoLink calls and saves finished images to a folder and gallery window.
  Turning on **Show Send Picture** in Settings → SSTV adds a second card for
  sending one. See [SSTV pictures](sstv.md).

Settings (⌘,) configures accounts (AllStarLink, EchoLink), audio configs,
microphone profiles and characterization, serial PTT, Bluetooth PTT, transmit
timeout, SSTV, and audio devices.

The running version is displayed in the popover footer. When a newer one has been
published, an **Update** button appears beside it. See
[New versions of astar](updates.md).

## Settings navigation

Open Settings with the gear button at the top right of the window, the one at the
bottom left, or ⌘,.
Settings is a vertical list of collapsible sections: Audio configs, Mic
Profiles, Transmit, Operator, AllStarLink, EchoLink, DMR, NXDN, RadioID
database, Hardware, Vocoders, Favorites, Reflector directory, Spectrum,
Recording, SSTV, Updates, and Backup.

Click any section header (triangle or title) to expand or collapse it.

* **Expand All / Collapse All** — button at the top right of the Settings
  window toggles every section at once.
* **Option-click a disclosure triangle** — expands or collapses all sections
  together, matching Finder list view.
* **Inline "+" buttons** — Hardware, Audio configs, and Mic Profiles keep their
  "+" button visible when collapsed; clicking it expands the section and adds a
  new entry.
* **Deep links** — buttons elsewhere in the app (such as *Open Hardware
  Settings…* or *Open EchoLink Settings…*) expand the target section and scroll
  to it automatically.

Expanded/collapsed state persists across launches. On first launch, only
Operator and AllStarLink are expanded. This UI state is local to your Mac and
is not included in exported `.astarconfig` files.

With VoiceOver, each section header is exposed as a button announcing its name
and expanded/collapsed state. With keyboard navigation enabled in System
Settings → Keyboard, use Tab to move between headers and Space to toggle them.

## Networks

| Network | Notes |
|---|---|
| **AllStarLink (IAX2)** | Primary target. Dials nodes using the `app_rpt` link-layer dialect over IAX2. |
| **M17** | Native support including reflectors. Transmits your callsign, so configure it before keying. M17 needs nothing installed: astar carries its own Codec 2. The original Codec 2 library is an optional choice in Settings → Vocoders (see [Vocoders](vocoders.md) and [Codec 2 reference](../build/prerequisites.md#codec-2-reference-optional)). |
| **EchoLink** | Sign in with a validated callsign, browse and search the station list, connect, talk, and chat. Built-in GSM 06.10 codec. See [EchoLink](echolink.md). |
| **D-Star** *(dongle or software vocoder)* | XLX/XRF reflectors over DExtra. Uses AMBE via a **hardware vocoder dongle** added in [Settings → Hardware](hardware.md#using-a-stick), or the built-in software vocoder (always available when selected). See [Digital voice](hardware.md#digital-voice). |
| **System Fusion** *(needs a dongle)* | YSF reflectors, transmit and receive. Uses AMBE+2 (hardware dongle only). |
| **NXDN** *(needs a dongle; receive only)* | Talkgroup on an NXDNReflector. Configure your NXDN ID in Settings → NXDN. |
| **P25** *(in testing; receive only, no dongle)* | Reflector monitoring, decoded in software. See [Listening to P25 reflectors](p25.md). |
| **DMR** *(needs a dongle; receive only)* | Talkgroup and timeslot on a network master. Configure your radio ID and each network's password in Settings → DMR. See [Setting up DMR](dmr.md). |

## Audio and PTT hardware

astar supports generic USB radio interfaces (serial PTT + USB audio), with the
AllScan UCI150 as the reference device. See [Hardware](hardware.md) for macOS
driver details and PTT wiring.

The PTT button on an **Inrico B02PTT** Bluetooth speaker-mic is also supported;
a config uses either Bluetooth PTT or a USB radio interface. See
[Bluetooth PTT button](bluetooth-ptt.md).

## Section contents

* [First run](first-run.md) — installation through first contact.
* [Audio configs](configs.md), [Favorites and recents](favorites.md), and
  [Reflector directory](reflectors.md) — saved setups and directory lookup.
* [Hardware](hardware.md), [Bluetooth PTT button](bluetooth-ptt.md), and
  [Vocoders](vocoders.md) — USB radio interfaces, PTT, and vocoder dongles.
* [The call spectrum](spectrum.md) — reading the 2D and 3D views of a call's
  sound.
* [The mic analyzer](mic-analyzer.md) — finding and removing the steady tones a
  microphone picks up.
* [EchoLink](echolink.md) — sign-in and connecting to stations.
* [Setting up DMR](dmr.md) — your radio ID, network passwords, and testing them.
* [Recording](recording.md) and [SSTV pictures](sstv.md) — call recording, and
  receiving and sending SSTV pictures.
* [Packet log](packet-log.md) — capturing call packets for bug reports.
* [New versions of astar](updates.md) — the Update button, and turning it off.

A full day-to-day operating guide is not written yet; see
[Using astar](usage.md).
