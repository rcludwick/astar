---
icon: lucide/radio-tower
---

<div class="astar-hero" markdown>
<div class="astar-hero__copy" markdown>

# astar

[Download for macOS](https://github.com/rcludwick/astar/releases/latest){ .md-button .md-button--primary }
[:fontawesome-brands-discord: Join the Discord](https://discord.gg/zDz5R8rVAM){ .md-button }
[Build it from source](build/index.md){ .md-button }

macOS 14 or later. Pick `astar.dmg` for Apple Silicon Macs or
`astar-intel.dmg` for Intel Macs.

astar is a digital-voice softclient for **AllStarLink**, **EchoLink**, and
**M17**. It connects directly over the network without a radio, hotspot, or
repeater, handling audio, push-to-talk, DTMF, and level metering.

The macOS app also supports **D-Star** (DExtra to XLX/XRF reflectors) and
**System Fusion** (YSF reflectors). System Fusion requires a USB AMBE vocoder
dongle (**DVMEGA DVstick 30**, **DVMEGA DVstick 33** or **ThumbDV / DV3000**). D-Star uses the
dongle by default, or its built-in software vocoder with no extra hardware.

Protocol, codec, and audio logic live in a shared Rust engine, with native
front-ends per platform.

!!! info "Beta"

    astar is in beta and under active development. AllStarLink is the primary
    target. M17 requires no extra install — Codec 2 is linked into the macOS
    app as of `0.1.4beta`. D-Star and System Fusion are supported; System
    Fusion requires a hardware vocoder dongle, while D-Star uses either the
    dongle or the built-in software vocoder (see
    [Digital voice](macos/hardware.md#digital-voice)). Other protocols in the
    repository are work in progress and not yet supported.

    The release download is Developer ID-signed and notarized, so it opens
    without a Gatekeeper override. It needs macOS 14 (Sonoma) or later;
    the last release for macOS 13 is 0.1.27-beta.
    There is no Homebrew tap, cask, or App Store listing.

Questions and bug reports are welcome on the
[astar Discord](https://discord.gg/zDz5R8rVAM).

</div>
<div class="astar-hero__shot" markdown>
![The astar popover on macOS: connected to a node, with live TX and RX meters, the levels and spectrum view, and the DTMF dialpad open](images/macos-app.png)
</div>
</div>

## Networks

| Network | Transport | Voice codec | Dials | Identifies as |
|---|---|---|---|---|
| AllStarLink | IAX2 (RFC 5456), UDP 4569 | µ-law / A-law / signed-linear (8 or 16 kHz), negotiated | Node numbers | Node number, via the allstarlink.org portal |
| M17 | UDP 17000 | Codec 2 3200 | Reflector + module | Callsign |
| EchoLink | UDP 5198 (audio) and 5199 (control) | GSM 06.10 | Callsign or node number | Validated callsign, logged in to the EchoLink directory |
| D-Star *(dongle or software)* | DExtra, UDP 30001 | AMBE (dongle or built-in software vocoder) | XLX/XRF reflector + module | Callsign |
| System Fusion *(needs a dongle)* | YSF reflector protocol, UDP 42000 | AMBE+2 DN, on the dongle | YSF reflector | Callsign |
| NXDN *(needs a dongle; receive only)* | NXDNReflector, UDP 41400 | AMBE+2, on the dongle | Talkgroup on a reflector | Callsign + NXDN ID |
| DMR *(needs a dongle; receive only)* | MMDVM/homebrew repeater protocol, UDP 62031 | AMBE+2, on the dongle | Talkgroup + timeslot on one network's master | DMR radio ID (radioid.net) |

M17 transmits your callsign on the air. AllStarLink identifies by node number
and authenticates against the AllStarLink portal rather than a per-node secret.

D-Star uses AMBE and runs on a hardware vocoder dongle by default. Because
D-Star's AMBE patent has expired, astar includes a built-in software vocoder
for D-Star that can be selected in Settings → Vocoders. System Fusion, NXDN,
and DMR always require a dongle. See
[Digital voice](macos/hardware.md#digital-voice) for details and supported
hardware.

## Recording and SSTV

* **SSTV pictures.** When an SSTV picture is received on an AllStarLink or
  EchoLink call, the macOS app decodes and displays it live and saves it to a
  gallery. It can also [send a picture](macos/sstv.md#sending-a-picture) of your
  own, once you turn that on in Settings. See [SSTV pictures](macos/sstv.md).
* **Call recording.** The macOS app records calls on demand, and
  [astar-server](server/recording.md) can record every transmission on a node.
* **Net recorder.** [`astar-netrec`](netrec.md) joins scheduled M17 and D-Star
  nets receive-only and saves audio, a talker log, decoded SSTV images, and a
  1080p video of the net. It can also stream public nets live to YouTube and
  Twitch. [astar-server](server/nets.md) serves those recordings in a browser.

## Where to start

<div class="grid cards" markdown>

-   __[The macOS app](macos/index.md)__

    SwiftUI menu-bar client (`NSStatusItem` popover) with an optional Dock
    icon. macOS 14 or later. [Build from source](build/macos-app.md).

-   __[astar-server](server/index.md)__

    Node daemon: answers AllStarLink calls, links nodes, bridges EchoLink and
    Discord, and serves a listener page and net recordings.

-   __[The net recorder](netrec.md)__

    `astar-netrec` records scheduled nets, saves decoded SSTV pictures, renders
    session video, and streams public nets live.

-   __[Building astar](build/index.md)__

    Toolchains, Rust workspace, Swift xcframeworks, `astar-server`, and the
    paused Iced client for Windows and Linux.

-   __astar-lib__

    Core Rust engine: IAX2 framing and session state, codecs, audio I/O, PTT
    backends, and the multi-network station facade. Exposed to Swift and Python
    via a C ABI.

-   __[Protocol notes](reference/index.md)__

    Reference notes on `app_rpt`'s IAX2 link layer and Web Transceiver call
    flow, cited to source, wire captures, or RFC 5456.

</div>

## Hardware

For push-to-talk, astar supports generic USB radio interfaces (serial PTT + USB
audio), using the AllScan UCI150 (WCH CH343) as the reference device. Raw USB
is the default transport and requires no driver; the tty transport is opt-in
and requires WCH's driver on macOS. See [Hardware](macos/hardware.md).

On macOS, the PTT button on an **Inrico B02PTT** Bluetooth speaker-mic also
keys astar, with its mic and speaker used as a standard Bluetooth headset. See
[Bluetooth PTT button](macos/bluetooth-ptt.md).

System Fusion, NXDN, and DMR require a hardware vocoder dongle (**DVMEGA
DVstick 30**, **DVMEGA DVstick 33** or **ThumbDV / DV3000**) because AMBE+2 remains under patent with
no freely licensable software implementation. D-Star uses the older AMBE codec
(expired patent) and runs on either the dongle or the built-in software
vocoder. See [Vocoders](macos/vocoders.md).

## Architecture

All protocol, audio, and PTT logic lives in the Rust crates. Each front-end is
a native UI over that shared engine.

## Platform support

| Platform | State |
|---|---|
| macOS 14+ | Supported. Menu-bar app; signed, notarized [download](https://github.com/rcludwick/astar/releases/latest) for Apple Silicon (`astar.dmg`) and Intel (`astar-intel.dmg`), or [build from source](build/macos-app.md). |
| Windows / Linux | Paused. The engine is cross-platform and an [Iced](https://iced.rs) client (`apps/gui`) builds and runs on both, but it is unfinished and is not tested or published; newer features (including SSTV) are macOS-only. A replacement client matching the macOS app is planned. [Building it](build/clients.md) is documented; usage is not. |
| Linux / macOS servers | `astar-server` and `astar-netrec` build from source and run on both. See [astar-server](server/index.md) and [the net recorder](netrec.md). |
| iOS | Targeted. The Xcode project includes a multiplatform target, but there is no shipping iOS client. |

The macOS app is the only published binary; other deliverables are built from
source. Usage documentation currently covers macOS.

## Community

[**astar on Discord**](https://discord.gg/zDz5R8rVAM) — questions, bug reports,
and on-air beta testing.

## License

**AGPL-3.0-only** for all first-party code in the repository. Vendored
third-party components keep their own licenses: `ambe-thumbdv`
(MIT/Apache-2.0), Codec 2 and Bruce Perens' D-Star vocoder (LGPL), LAME for
the server's MP3 stream (LGPL), the `sstv` fork (MIT), and the Inter typeface
(SIL Open Font License). See [License](about/license.md) for the full list.
