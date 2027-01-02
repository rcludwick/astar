// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

#if os(macOS)
    import AppKit
#endif

extension MainPanel {
    var mainPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            // Scroll the middle (status + connect/call controls + Quick settings)
            // so it clips/scrolls when the window is short instead of pushing the
            // footer off the bottom edge. Header stays pinned above, Divider +
            // footer stay pinned below (the ScrollView takes the flexible space —
            // no Spacer needed).
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    statusRow.mainCard()

                    if isInCall {
                        VStack(alignment: .leading, spacing: 0) {
                            meters
                            levelsAndSpectrum
                            callControls
                            // Directly under the button it explains: a
                            // forced stop leaves the sources it cut off
                            // latched, and this says why the next press
                            // waits for a release.
                            ForcedStopBanner()
                            if bluetooth.spec != nil {
                                BluetoothPTTChip()
                            }
                            if let recordingError = session.recordingError {
                                // One line, under the controls it is about:
                                // a recording that could not start or
                                // stopped by itself (disk, folder).
                                Text(recordingError)
                                    .font(.astar(.caption))
                                    .foregroundStyle(AstarColor.badText)
                                    .lineLimit(shortLineLimit)
                                    .truncationMode(.tail)
                                    .help(recordingError)
                                    .padding(.horizontal, 14)
                                    .padding(.bottom, 8)
                            }
                            if session.recordingSettings.debugMode,
                                let packetLogError = session.packetLogError
                            {
                                // A press that was refused or a capture
                                // that stopped by itself, shown here.
                                Text(packetLogError)
                                    .font(.astar(.caption))
                                    .foregroundStyle(AstarColor.badText)
                                    .lineLimit(shortLineLimit)
                                    .truncationMode(.tail)
                                    .help(packetLogError)
                                    .padding(.horizontal, 14)
                                    .padding(.bottom, 8)
                            }
                        }
                        .mainCard()

                        // The far station and the chat. Meters, PTT and
                        // the time-out stay in the call card above.
                        if session.activeCallNetwork == .echolink {
                            EchoLinkCallPane(onDisconnect: disconnect)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .mainCard()
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            connectControls
                            // Before the call: is the button linked and in
                            // range? Only when this config's PTT hardware is
                            // the Bluetooth button.
                            if bluetooth.spec != nil {
                                BluetoothPTTChip()
                            }
                        }
                        .mainCard()
                    }

                    // An SSTV picture airing or just received. Outside
                    // the in-call branch, so one that ends as the call
                    // drops is still there to see.
                    if session.sstvPanelVisible, let live = session.sstvLive {
                        SstvPanelView(
                            content: SstvPanelContent(live),
                            onDismiss: session.dismissSstvPanel,
                            onShowAll: navigation.showSstvGallery
                        )
                        .mainCard()
                        .transition(.opacity)
                    }
                    // Kept while a picture is going out, so Stop stays reachable
                    // even if the setting is turned off mid-send.
                    if SstvSendCard.isShown(
                        sendPictureCapable: PlatformCapabilities.sendPicture,
                        sendShown: session.sstvSettings.sendShown || session.sstvOutgoing != nil)
                    {
                        SstvSendCard().mainCard()
                    }

                    if let errorText = dialer.errorText {
                        Text(errorText)
                            .font(.astar(.caption))
                            // Orange, not red: this is the app's warning
                            // colour everywhere else — the credentials
                            // prompt, the config-transfer notice, the
                            // serial warnings, the mic analyzer's own
                            // error line. A dial that failed is something
                            // to fix, not a fault in the app.
                            .foregroundStyle(AstarColor.warnText)
                            .padding(.horizontal, 6)
                        // Vocoder trust: the one connect failure with a
                        // single obvious fix gets a button to it.
                        if VocoderSetupPrompt.offersSettings(for: errorText) {
                            AstarWrap(spacing: 8) {
                                Button {
                                    navigation.showSettings(at: .hardware)
                                } label: {
                                    Label("Open Hardware Settings…", icon: .cpu)
                                }
                                .astarButton(size: .small)
                                // D-Star only, and only where this build
                                // has the software vocoder: the one-click
                                // alternative to finding a stick. Still the
                                // operator's choice, never automatic.
                                if VocoderSetupPrompt.offersSoftwareSwitch(for: errorText),
                                    vocoders.softwareVocoderCompiled
                                {
                                    Button {
                                        vocoders.setDStarVocoder(.software)
                                    } label: {
                                        Label(
                                            "Use the Software Vocoder for D-Star",
                                            icon: .cpu)
                                    }
                                    .astarButton(size: .small)
                                    .help(
                                        "D-Star runs its voice on this \(DeviceWords.device) instead of a "
                                            + "vocoder stick. Change it back in Settings → Vocoders."
                                    )
                                }
                            }
                            .padding(.horizontal, 6)
                        }
                    }

                    // A lost P25 link: the line above says so, and this
                    // dials the same target again in one press.
                    if !isInCall, let lost = session.p25LostTarget {
                        p25ReconnectRow(lost)
                    }

                    if !isInCall, vocoders.suggestsAdding, !vocoderHintDismissed {
                        vocoderHint
                    }

                    // astar-hfpout — a speaker or mic whose stream
                    // stopped and could not be rebuilt. Same slot and
                    // colour as the dial failures above: the call is up
                    // but deaf (or mute), and this says which device.
                    if let warning = session.audioDeviceWarning {
                        Label(warning, icon: .speakerOff)
                            .font(.astar(.caption))
                            .foregroundStyle(AstarColor.warnText)
                            .padding(.horizontal, 6)
                            .accessibilityLabel(warning)
                    }

                    // astar-9d41 — two devices reporting one name. Sits
                    // directly under the dial card rather than down in
                    // Quick settings: it explains why a device you just
                    // plugged in is not in the list, which is a question
                    // you ask before you go looking for the picker.
                    //
                    // Gated on the SELECTED devices. A clash among hardware
                    // this rig is not using does not affect the call you are
                    // about to make, and a banner that is always on is one
                    // people learn to stop reading. Settings keeps the
                    // unconditional warning, where choosing devices is the
                    // job at hand.
                    if let clash = AudioDeviceList.collisionWarning(
                        inputs: deviceMonitor.inputs,
                        outputs: deviceMonitor.outputs,
                        selectedInput: selectedInputDevice,
                        selectedOutput: selectedOutputDevice)
                    {
                        Label(clash, icon: .warningFill)
                            .font(.astar(.caption))
                            .foregroundStyle(AstarColor.warnText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6)
                            .accessibilityLabel("Duplicate device names")
                    }

                    if selectedNetwork.showsDialpad {
                        dialpadSection
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    quickSettings
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                // Animate the network-switch-driven appear/disappear of the dial
                // card's conditional content (M17 callsign field, credentials
                // caption, Dialpad disclosure) instead of letting them pop.
                // Scoped to `networkRaw` specifically — SwiftUI's value-keyed
                // `.animation(_:value:)` only engages for changes to THAT value,
                // unlike the old value-less `.animation(_:)` that would sweep up
                // every update in the subtree. The 20 Hz meters/status ticks
                // below (`isInCall` card, `levelsAndSpectrum`) are driven by
                // `session`/`CallMeters` state, not `networkRaw`, so they stay
                // un-animated here — no risk of mushy VU meters.
                .astarAnimation(.easeInOut(duration: 0.18), value: dialer.networkRaw)
            }

            Divider()
            footer
        }
    }

    /// With large text the switch goes under the status, which then has the
    /// card's whole width.
    var statusRow: some View {
        Group {
            if textSize.stacksRows {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        statusDot
                        // Beside the badges or a long name it would lie
                        // across them.
                        VStack(alignment: .leading, spacing: 1) {
                            statusColumn
                            RTTLabel(meters: session.meters)
                        }
                        Spacer(minLength: 0)
                    }
                    transmitSwitch
                }
            } else {
                HStack(spacing: 10) {
                    statusDot
                    statusColumn
                        // astar-5e2c: the text column takes its ideal width
                        // BEFORE the Spacer gets any. Without this the column,
                        // the RTT readout and the Spacer all sat at priority 0,
                        // so an HStack split the spare width between them — the
                        // Spacer claimed a share it did not need and the status
                        // text was squeezed into eliding "Connected" and
                        // wrapping the node label, while the row visibly still
                        // had room. Priority orders who is satisfied first; the
                        // Spacer now collapses to whatever is genuinely left
                        // over.
                        .layoutPriority(1)
                    // Round-trip time right next to the connection status.
                    RTTLabel(meters: session.meters)
                    Spacer()
                    transmitSwitch
                        .fixedSize()
                        // On the iPhone a finger's reach goes into the row's
                        // padding.
                        .padding(.vertical, AstarMetrics.touchTarget > 0 ? -8 : 0)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusDot: some View {
        Circle()
            .fill(statusColor)
            .frame(width: 9, height: 9)
            // astar-a9c3 F5: purely decorative — the title text right next
            // to it already carries the connection state.
            .accessibilityHidden(true)
    }

    /// Enable TX: on by default. Off = listen-only (monitor) mode. Green when
    /// transmit is enabled, red when disabled.
    private var transmitSwitch: some View {
        AstarSwitch(
            session.txDisabled ? "TX disabled" : "TX enabled",
            isOn: Binding(
                get: { !session.txDisabled },
                set: { session.setTxDisabled(!$0) }
            )
        )
        .foregroundStyle(session.txDisabled ? AstarColor.badText : AstarColor.goodText)
        .font(.astar(.caption))
        .help(session.txDisabled ? "Transmit disabled — listen only" : "Transmit enabled")
    }

    private var statusColumn: some View {
        VStack(alignment: .leading, spacing: 1) {
            // Title never wraps and never elides (astar-cfc1, astar-5e2c).
            // lineLimit(1) stops it breaking mid-word; fixedSize makes it
            // render at its ideal width instead of accepting a narrower
            // proposal, which is what put an ellipsis on "Connected" while
            // the row still had room. layoutPriority alone did not cover it:
            // it orders who gives way, but Text stays willing to compress, so
            // a tight proposal still truncated the one string in this row that
            // is a fixed, known word rather than user data. Same treatment the
            // badges below and the TX toggle at the trailing edge already use.
            // At the largest text sizes "Not connected" is wider than a
            // phone, and it has the row nearly to itself, so it wraps.
            Text(statusTitle)
                .font(.astar(.callout, .medium))
                .lineLimit(textSize.stacksRows ? nil : 1)
                .fixedSize(horizontal: !textSize.stacksRows, vertical: textSize.stacksRows)
                .layoutPriority(1)
            // Codec/network badges (astar-eb6c/astar-9b3e/astar-cfc1): broken
            // onto their own line below the title, not sharing it. At the
            // popover's minimum width there's no room for "Connected" plus
            // "G.711 µ" plus "ASL" on one line — cramming them in was forcing
            // both the title and the badge text to wrap internally. fixedSize
            // keeps each badge's text on one line inside its capsule no
            // matter how tight the row gets.
            if hasStatusBadges {
                AstarWrap(spacing: 6) {
                    // Codec tag (astar-eb6c, always-on astar-ef35): names the
                    // negotiated codec whenever the call has one — green only
                    // for wideband (slin16), muted for the narrowband baseline.
                    if let format = session.negotiatedFormat {
                        let tint = format.isWideband ? AstarColor.good : AstarColor.secondary
                        Text(format.badge)
                            .font(.astar(.caption2, .semibold))
                            .foregroundStyle(
                                format.isWideband
                                    ? AstarColor.goodText : AstarColor.secondary
                            )
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(tint.opacity(0.15), in: Capsule())
                            .fixedSize()
                            .help(
                                "This call negotiated \(format.description) audio · \(format.bitrateLabel)"
                            )
                            // astar-a9c3 F5: VO otherwise reads the raw badge
                            // text ("G.711 µ") with no context — name it and
                            // read the same description + bitrate the .help
                            // tooltip gives sighted users.
                            .accessibilityLabel("Codec")
                            .accessibilityValue(
                                "\(format.description), \(format.bitrateLabel)")
                    }
                    // M17 codec tag (astar-bitrate): the engine only supports
                    // Codec 2 voice at 3,200 bit/s today (M17 Task 8), so this
                    // is a fixed label, not a per-call negotiated codec — the
                    // AllStar codec tag above stays empty for M17 (M17 doesn't
                    // negotiate a `VoiceFormat`). When the engine gains other
                    // M17 modes it should start reporting one, and this should
                    // read from the snapshot like the AllStar tag does.
                    if isInCall, session.activeCallNetwork == .m17 {
                        Text("C2 3200")
                            .font(.astar(.caption2, .semibold))
                            .foregroundStyle(AstarColor.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(AstarColor.badge, in: Capsule())
                            .fixedSize()
                            .help("Codec 2 voice at 3,200 bit/s (M17)")
                            // astar-a9c3 F5: same "Codec" context as the
                            // AllStar codec badge above.
                            .accessibilityLabel("Codec")
                            .accessibilityValue("Codec 2 voice at 3,200 bit/s")
                    }
                    // Network tag (astar-9b3e): latent until a second network
                    // is available; shows the ACTIVE CALL's network, never
                    // the (unselectable-today) picker choice. Gated on
                    // `isInCall` (astar-c7a1) — `activeCallNetwork` only
                    // clears in `disconnect()`, so without this a stale
                    // value could badge a card that's no longer live.
                    if isInCall, availableNetworks.count > 1,
                        let network = session.activeCallNetwork
                    {
                        Text(network.badge)
                            .font(.astar(.caption2, .semibold))
                            .foregroundStyle(AstarColor.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(AstarColor.badge, in: Capsule())
                            .fixedSize()
                            .help("Connected via \(network.displayName)")
                            // astar-a9c3 F5: name the badge so VO reads
                            // "Network, AllStar" rather than the bare "ASL".
                            .accessibilityLabel("Network")
                            .accessibilityValue(network.displayName)
                    }
                    // A network that ships in testing says so on the
                    // card for as long as the call lasts, not only in
                    // the picker it was chosen from.
                    if isInCall, let network = session.activeCallNetwork,
                        network.isInTesting
                    {
                        InTestingTag(network: network)
                    }
                }
            }
            if let dialedNode = session.dialedNode, isInCall {
                // Show the saved name (favorite/directory label) when known,
                // else the bare node number. Resolver lets astar-6c65 add a
                // callsign source later. `directoryRevision` re-reads on edits.
                let _ = directoryRevision
                HStack(spacing: 6) {
                    // One line, truncating (astar-5e2c). Without a
                    // lineLimit this wrapped: a repeater name plus node
                    // number split across two lines, which grew the card
                    // vertically and pushed the level graphs down. It is
                    // also the row's pressure valve — an unbounded
                    // wrapping Text refuses to compress below its longest
                    // word, so the width had nowhere to go but the window.
                    // This is the one string here that is user data and
                    // can be arbitrarily long, which makes it the right
                    // thing to elide, unlike the fixed status title.
                    Text(connectedNodeLabel(for: dialedNode))
                        .font(.astar(.caption2))
                        .foregroundStyle(AstarTone.secondary)
                        .lineLimit(shortLineLimit)
                        .truncationMode(.tail)
                    talkTimerDot
                }
            }
            // Who last keyed up, on whichever digital network is
            // live — and, on D-Star, anything they sent as slow data.
            // It is most of the point of listening in: a reflector
            // with no talker line is an anonymous voice. AllStar is
            // excluded because IAX2 carries no talker identity at all
            // (`Network.isDigitalVoice`); a new network opts in there
            // and gets this line without touching the popover.
            if isInCall, session.activeCallNetwork?.isDigitalVoice == true {
                talkerLine
            }
        }
    }

    /// The repeater-courtesy talk-timer dot (astar-fda3): a small circle next
    /// to the connected-node name that's visible ONLY while transmitting and
    /// ramps green → amber → red as the current continuous transmission
    /// approaches the per-node limit. Hidden when unkeyed or when the timer is
    /// disabled for this node. `directoryRevision` re-reads the per-node
    /// override after a Settings edit. Subtle, light+dark; the color change is
    /// animated so it eases between phases rather than snapping.
    @ViewBuilder private var talkTimerDot: some View {
        let _ = directoryRevision
        if let phase = session.talkTimerPhase(
            defaultEnabled: talkTimerDefaultEnabled,
            defaultLimitSeconds: talkTimerDefaultMinutes * 60)
        {
            Circle()
                .fill(talkTimerColor(phase))
                .frame(width: 8, height: 8)
                .astarAnimation(.easeInOut(duration: 0.25), value: phase)
                .help(talkTimerHelp(phase))
                .accessibilityLabel("Talk timer")
                .accessibilityValue(talkTimerHelp(phase))
        }
    }

    private func talkTimerColor(_ phase: TalkTimer.Phase) -> Color {
        switch phase {
        case .green: return AstarColor.good
        case .amber: return AstarColor.warn
        case .red: return AstarColor.bad
        }
    }

    private func talkTimerHelp(_ phase: TalkTimer.Phase) -> String {
        // astar-b167: wording now lives in AstarCore's `TalkTimer.help(for:)`
        // so the dot's tooltip/VO value and the accessibility announcer
        // (`AccessibilityAnnouncementPlanner`) can never disagree.
        TalkTimer.help(for: phase)
    }

    /// The last-heard line: whoever most recently keyed up on the live
    /// digital network, and — on D-Star only, because only D-Star has one
    /// — the slow-data message they sent with it.
    ///
    /// Network-agnostic by design. `session.lastHeard` is already the
    /// active network's own talker (D-Star's header callsign, YSF's
    /// frame-header callsign, M17's LSF source), so a network added later
    /// lights this line up without a change here.
    ///
    /// **Last heard, not talking now.** The engine keeps every one of
    /// those past end-of-transmission on purpose, so this names whoever
    /// most recently keyed up rather than whoever is keyed right now —
    /// the status dot and the RX meter are what say that. Absent entirely
    /// until the first transmission, because an empty "Hearing —" reads
    /// as a fault when the truth is that the reflector has simply been
    /// quiet.
    ///
    /// **Why a history and not just one name.** One line is a lie on a
    /// busy reflector: a station that keys a short tail after every over
    /// — observed on M17-KCW — overwrites the name of whoever was
    /// actually talking, so the operator reads the courtesy tone as the
    /// conversation. The two rows under the first put the real talker
    /// back on screen. They are the tail of `session.heardHistory`, which
    /// `CallSession` already caps at three rows from the active network.
    ///
    /// The first history row is *usually* the station the `Last heard`
    /// line already names, so it is dropped — but only when the callsigns
    /// actually match. They do not always: a blank or whitespace callsign
    /// is dropped from the history and not from `lastHeard`, the history
    /// is empty for one poll after a network switch, and it is empty when
    /// the engine read fails. Comparing rather than blindly dropping the
    /// first row is what keeps a real station from vanishing in those
    /// cases.
    ///
    /// **Attacker-controlled text.** Every line here — the talker, the
    /// slow data, each history callsign — is typed or keyed by whoever is
    /// on the reflector. `Text` renders them verbatim and interprets
    /// nothing, which is the whole requirement; the rows are keyed by
    /// offset because a callsign is neither unique nor trustworthy as
    /// identity.
    /// The talker line's first row, with the qualifier after it when there
    /// is one. "Encrypted" (P25 only today) means the over was muted, and
    /// it is the only thing on screen that says why the speaker stayed
    /// silent while the talker line moved — so it carries a lock, which
    /// reads at a glance where one more word in caption2 would not.
    /// Verbatim: the header holds a talker the far end chose.
    private func talkerHeader(_ header: String, note: String?) -> Text {
        guard let note else { return Text(verbatim: header) }
        return Text(verbatim: header + " · ")
            + Text(Image(systemName: AstarIcon.lockedFill.sfSymbol))
            + Text(verbatim: " " + note)
    }

    @ViewBuilder
    private var talkerLine: some View {
        if let talker = session.lastHeard {
            let rows = session.heardHistory
            // The history's newest row is the station `lastHeard` already
            // names — usually. When it is, it is dropped from the rows
            // below and its age dates the header instead, so the caption
            // says how stale the name is rather than implying it is live.
            let current = rows.first?.callsign == talker ? rows.first : nil
            let rest = current == nil ? rows : Array(rows.dropFirst())
            VStack(alignment: .leading, spacing: 1) {
                let headerAge = current.map { HeardAge.label(ms: $0.ageMs) }
                let spoken =
                    headerAge.map { HeardAge.spoken(callsign: talker, age: $0) } ?? talker
                talkerHeader(
                    headerAge.map { "Last heard \(talker) · \($0)" } ?? "Last heard \(talker)",
                    note: session.lastHeardNote
                )
                .font(.astar(.caption2))
                .foregroundStyle(AstarTone.secondary)
                .lineLimit(shortLineLimit)
                .truncationMode(.tail)
                .accessibilityLabel("Last heard")
                .accessibilityValue(
                    session.lastHeardNote.map { "\(spoken), \($0.lowercased()), muted" }
                        ?? spoken)
                // Slow data is typed by whoever is transmitting on the
                // reflector — attacker-controlled text from astar's point
                // of view. `Text` renders it verbatim and interprets
                // nothing, which is the whole requirement; the line limit
                // stops a long one reflowing the status card. The bubble
                // symbol is what keeps it from reading as another
                // callsign row: it is a message, and it is the only line
                // here that is not a station.
                if session.activeCallNetwork == .dstar,
                    let message = session.dstarSlowText, !message.isEmpty
                {
                    Label(message, icon: .slowData)
                        .font(.astar(.caption2))
                        .foregroundStyle(AstarTone.tertiary)
                        .lineLimit(shortLineLimit)
                        .truncationMode(.tail)
                        .help(message)
                        .accessibilityLabel("Message")
                        .accessibilityValue(message)
                }
                // The history is its own group: a couple of points of air
                // above the first row separate the stations heard earlier
                // from the talker (and the message) above them.
                ForEach(Array(rest.enumerated()), id: \.offset) { index, row in
                    let age = HeardAge.label(ms: row.ageMs)
                    Text("\(row.callsign) · \(age)")
                        .font(.astar(.caption2))
                        .foregroundStyle(AstarTone.tertiary)
                        .lineLimit(shortLineLimit)
                        .truncationMode(.tail)
                        .padding(.top, index == 0 ? 2 : 0)
                        .help("\(row.callsign) · \(age)")
                        .accessibilityLabel("Heard earlier, \(index + 1) of \(rest.count)")
                        .accessibilityValue(HeardAge.spoken(callsign: row.callsign, age: age))
                }
            }
        }
    }

    /// Hold to Talk first, and the buttons beside it or, where they would leave
    /// it too little, under it. One layout does both: the row changes as a
    /// recording starts, and a Hold to Talk made anew there would never be told
    /// that the finger on it was lifted.
    var callControls: some View {
        // At the accessibility text sizes, words beside the buttons would be
        // broken into syllables, so Hold to Talk always gets the whole width.
        AstarLeadRow(
            spacing: 10, leastLead: textSize.isAccessibilitySize ? 300 : 70, relativeTo: .callout
        ) {
            if !session.canTransmit {
                // Checked BEFORE listen-only: that is a setting the
                // operator can turn off, this is a property of the
                // network. Showing "TX disabled" here would invite
                // someone to go looking for the switch that fixes it.
                receiveOnlyIndicator
            } else if session.txDisabled {
                listenOnlyIndicator  // monitor mode: TX is hard-muted
            } else if session.voxEnabled {
                voxIndicator
            } else {
                pttButton
            }
            RecordButton()
            PacketCaptureButton()
            MonitorMuteButton()
            // Every control in this row wears `callControlChrome`, which
            // fixes one height for all of them (this button's natural one).
            Button(role: .destructive, action: disconnect) {
                AstarIconView(.hangUp)
                    .foregroundStyle(AstarColor.bad)
                    .padding(.horizontal, 14)
                    .callControlChrome(fill: AstarColor.control)
            }
            .callControlButton()
            .help("Disconnect")
            // astar-a9c3 F4: icon-only (phone.down.fill) — the single most
            // important in-call control after PTT.
            .accessibilityLabel("Disconnect")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// Hold-to-talk: press (or hold Spacebar) to key the mic, release to unkey.
    /// Only live once the call is answered.
    ///
    /// Everything it shows comes from `PTTButtonPresentation` with
    /// `onAir: session.ptt`, so it says ON AIR whenever any source holds the
    /// key. The text stays exactly as it was. This is the universal stop:
    /// while another source holds the key (`session.manualPressStops`),
    /// CallSession's Manual press runs `pttStopAll()` instead of keying,
    /// and every source that was holding must re-arm. The local press shows
    /// as a slightly darker idle fill, so a click registers instantly
    /// without claiming ON AIR before the engine says so.
    private var pttButton: some View {
        let onAir = PTTButtonPresentation.showsOnAirStyle(
            onAir: session.ptt, localPress: keyed)
        return
            pttTitle
            .frame(maxWidth: .infinity)
            .callControlChrome(
                fill: onAir
                    ? AstarColor.transmit : (keyed ? AstarColor.controlPressed : AstarColor.control)
            )
            .foregroundStyle(onAir ? AstarColor.onFill : AstarColor.primary)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in setKeyed(true) }
                    .onEnded { _ in setKeyed(false) }
            )
            .disabled(session.status != .answered)
            .opacity(session.status == .answered ? 1 : 0.4)
            .astarAnimation(.easeOut(duration: 0.08), value: session.ptt)
            // astar-a9c3 F1: a DragGesture's onChanged/onEnded is unreachable
            // through the accessibility system, and press-and-hold isn't
            // performable through VoiceOver anyway — so this is exposed as one
            // real button element with a LATCHING toggle action instead (press
            // once to key, again to unkey; a stop that never keys while
            // another source holds). Both the default action (plain VO+Space) and the
            // named one perform the same toggle; `.disabled` above already
            // keeps `setKeyed` from firing while not answered, and `setKeyed`
            // itself still guards `session.status == .answered` before
            // keying, so this can't bypass that safety.
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Push to talk")
            .accessibilityValue(
                PTTButtonPresentation.accessibilityValue(
                    onAir: session.ptt, localPress: keyed)
            )
            .accessibilityHint(
                PTTButtonPresentation.accessibilityHint(
                    manualPressStops: session.manualPressStops)
            )
            .accessibilityAction { toggleFromAccessibility() }
            .accessibilityAction(named: "Toggle transmit") { toggleFromAccessibility() }
    }

    /// What Hold to Talk says. On the iPhone the idle title can take two
    /// lines and ON AIR one, so the idle one always keeps its room: a press
    /// must not move the buttons under the finger.
    private var pttTitle: some View {
        ZStack {
            #if os(iOS)
                Text(PTTButtonPresentation.title(onAir: false, localPress: false)).hidden()
            #endif
            Text(PTTButtonPresentation.title(onAir: session.ptt, localPress: keyed))
        }
    }

    /// VoiceOver's latching stand-in for press-and-hold. The steps are
    /// `PTTButtonPresentation.accessibilityToggleSteps`. While another
    /// source holds the key, one activation releases a latched press (if
    /// any) and then runs `stopAllTransmit()`, which only ever unkeys. The
    /// stop is never built from a press: `manualPressStops` is up to one
    /// poll old, and a press made just after the other source let go would
    /// key Manual for an instant from a control whose hint said "Stop".
    private func toggleFromAccessibility() {
        let steps = PTTButtonPresentation.accessibilityToggleSteps(
            keyed: keyed, manualPressStops: session.manualPressStops)
        for step in steps {
            switch step {
            case .press: setKeyed(true)
            case .release: setKeyed(false)
            case .stopAll: session.stopAllTransmit()
            }
        }
    }

    /// Replaces the hold-to-talk button while VOX is active: the radio keys from
    /// your voice, so there's nothing to hold — show live keyed state instead.
    private var voxIndicator: some View {
        let onAir = "ON AIR (VOX)"
        let listening = "VOX listening…"
        return ZStack {
            #if os(iOS)
                // Either can take more lines than the other, so both keep
                // their room: VOX keys by itself, and Disconnect must not
                // move just as a finger comes down on it.
                Text(onAir).hidden()
                Text(listening).hidden()
            #endif
            Text(session.ptt ? onAir : listening)
        }
        .frame(maxWidth: .infinity)
        .callControlChrome(fill: session.ptt ? AstarColor.transmit : AstarColor.control)
        .foregroundStyle(session.ptt ? AstarColor.onFill : AstarColor.primary)
        .astarAnimation(.easeOut(duration: 0.08), value: session.ptt)
        // astar-a9c3 F1: a labeled read-only status element — no action,
        // VOX keys itself from voice.
        .accessibilityElement()
        .accessibilityLabel("VOX")
        .accessibilityValue(session.ptt ? "on air" : "listening")
    }

    /// Replaces the PTT/VOX control on a network astar can receive but not
    /// transmit — NXDN today, System Fusion until 2026-09-06.
    ///
    /// A PTT button that did nothing would be worse than an absent one:
    /// the operator would key, hear nothing happen, and reasonably assume
    /// the radio or the link was broken. Naming the reason costs one line
    /// and answers the question before it is asked.
    ///
    /// The network is read live rather than written into the string, so
    /// the sentence stays true as networks gain and lose transmit paths —
    /// this text and `CallSession.canTransmit` cannot drift apart.
    private var receiveOnlyIndicator: some View {
        let name = (session.activeCallNetwork ?? .allstar).displayName
        return Label(
            "Receive only — astar can't transmit \(name) yet",
            icon: .antenna
        )
        .frame(maxWidth: .infinity)
        .callControlChrome(fill: AstarColor.control)
        .foregroundStyle(AstarTone.secondary)
        .accessibilityElement()
        .accessibilityLabel("Receive only, astar cannot transmit \(name) yet")
    }

    /// Replaces the PTT/VOX control while listen-only (Disable TX) is on: makes it
    /// obvious the radio can't transmit.
    private var listenOnlyIndicator: some View {
        Label("TX disabled — listening only", icon: .microphoneOff)
            .frame(maxWidth: .infinity)
            .callControlChrome(fill: AstarColor.control)
            .foregroundStyle(AstarTone.secondary)
            // astar-a9c3 F1: labeled read-only status element, no action.
            .accessibilityElement()
            .accessibilityLabel("TX disabled, listening only")
    }

    /// The in-call "Levels & Spectrum" disclosure (astar-8b5b): the TX/RX level
    /// history graph plus the call spectrum, in 2D or 3D, behind an
    /// `AstarDisclosure`. Collapsed by default (`ui.spectrumExpanded`).
    /// Only shown while connected (it lives inside the `isInCall` card). The FFT
    /// poll is gated on "expanded AND connected" — it starts on expand and stops
    /// on collapse / disconnect / disappear, so it's zero-cost when collapsed.
    private var levelsAndSpectrum: some View {
        AstarDisclosure(isExpanded: $spectrumExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                LevelGraphView(session: session)
                    .frame(height: 60)
                callSpectrumGraph
                    .frame(minHeight: spectrum3D ? 200 : 120)
                    .overlay(alignment: .topTrailing) {
                        SpectrumViewSwitch(is3D: $spectrum3D, seconds: spectrumPace.seconds)
                            .padding(SpectrumViewSwitch.cornerInsets)
                            .darkWhen3D(spectrum3D)
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, AstarMetrics.touchTarget > 0 ? 0 : 6)
            .padding(.bottom, AstarMetrics.disclosureTail)
        } label: {
            Label("Levels & Spectrum", icon: .waveform)
                .font(.astar(.callout, .medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, AstarMetrics.disclosureEdge)
        .onAppear { callSpectrum.attach(session: session) }
        .onChange(of: spectrumExpanded) { _ in updateSpectrumPolling() }
        .onChange(of: isInCall) { _ in updateSpectrumPolling() }
        .onChange(of: spectrumPace) { _ in updateSpectrumPolling() }
        .onAppear { updateSpectrumPolling() }
        .onDisappear { callSpectrum.stop() }
    }

    /// The call spectrum in the view the 2D / 3D switch picked.
    @ViewBuilder
    private var callSpectrumGraph: some View {
        if spectrum3D {
            SpectrumRidges(
                history: callSpectrum.history, topHz: callSpectrum.topHz,
                scale: .forCall(floor: spectrum3DFloor), colors: spectrum3DColors,
                look: spectrum3DLook)
        } else {
            OverlaidSpectrumCanvas(
                tx: callSpectrum.tx, rx: callSpectrum.rx, topHz: callSpectrum.topHz
            )
            .background(
                RoundedRectangle(cornerRadius: AstarRadius.well, style: .continuous)
                    .fill(AstarColor.wellFaint))
        }
    }

    /// Start the FFT poll only while the disclosure is open AND connected; stop it
    /// otherwise (collapse, disconnect). Mirrors MicCharacterization's gating.
    /// The 3D history is cleared between calls only because `isInCall` goes false
    /// between them: a way to switch calls without that must clear it itself.
    /// A new pace comes through here too, and starts the graph afresh.
    private func updateSpectrumPolling() {
        if spectrumExpanded && isInCall {
            callSpectrum.attach(session: session)
            callSpectrum.start(pace: spectrumPace)
        } else {
            callSpectrum.stop()
        }
    }

    var meters: some View {
        VUMetersPane(session: session, meters: session.meters)
    }

    private var statusTitle: String {
        // A P25 link that timed out or hit a receive error ended on its
        // own; "Call ended" would read as if someone hung up.
        if !isInCall, session.p25LostTarget != nil { return "P25 link lost" }
        switch session.status {
        case .idle: return "Not connected"
        case .dialing: return "Connecting…"
        case .answered: return "Connected"
        case .hangup: return "Call ended"
        }
    }

    private var statusColor: Color {
        if !isInCall, session.p25LostTarget != nil { return AstarColor.warn }
        switch session.status {
        case .idle: return AstarColor.idle
        case .dialing: return AstarColor.warn
        case .answered: return AstarColor.good
        case .hangup: return AstarColor.idle
        }
    }
}
