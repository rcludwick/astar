// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

/// The "In testing" capsule: the same family as the status card's codec
/// and network badges — caption2, semibold, a secondary capsule — with a
/// test-tube symbol so it does not read as another network name. Secondary
/// rather than orange on purpose: it is information, not a warning, and
/// orange is this popover's colour for something to fix.
struct InTestingTag: View {
    let network: Network

    var body: some View {
        Label("In testing", icon: .inTesting)
            .labelStyle(.titleAndIcon)
            .font(.astar(.caption2, .semibold))
            .foregroundStyle(AstarColor.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(AstarColor.badge, in: Capsule())
            .fixedSize()
            .help(
                "\(network.displayName) is new in this release and still being tested. "
                    + "It receives only."
            )
            .accessibilityLabel("\(network.displayName) in testing")
    }
}

/// A compact dBFS level bar (−60…0 dB → empty…full), brightened while keyed.
/// The status card's RTT readout. A leaf that observes `CallMeters` directly
/// so RTT ticks re-render only this label, not the whole popover (astar-3e04).
struct RTTLabel: View {
    let meters: CallMeters

    var body: some View {
        if let rtt = meters.rttMS {
            // Whole or not at all (astar-5e2c). No amount of layout priority
            // can win this row: the codec/network badges beside it are
            // fixedSize, so the status column cannot compress below their
            // combined width, while a Text's minimum is zero. Every point of
            // deficit therefore lands here. Measured on a 310pt window with a
            // legacy scroller the row has 243pt to spend and wants ~255, and
            // the readout was handed 5pt of it — rendering "93 ms" as a bare
            // "9". Priority tweaks only moved which wrong thing was shown:
            // unbounded it wrapped one character per line into a vertical
            // strip, lineLimit(1) truncated it to a single digit.
            //
            // A latency figure clipped to its first digit is a WRONG NUMBER on
            // screen, which is worse than no number: "9" and "93" and "935" ms
            // are three very different calls. So ViewThatFits renders it at its
            // full ideal width or drops it entirely, and the width it would
            // have taken goes back to the connected-node label. It returns by
            // itself the moment the window is widened.
            //
            // Still not fixedSize at the row level — that made the window jump
            // wider the moment a call answered. The pin lives inside the first
            // branch, where it means "this width or nothing" rather than
            // "grow the window to fit me".
            ViewThatFits(in: .horizontal) {
                Text("\(rtt) ms")
                    .font(.astar(.caption, face: .digits))
                    .foregroundStyle(AstarTone.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Color.clear.frame(width: 0, height: 0)
            }
        }
    }
}

/// The TX/RX VU pair. A leaf that observes `CallMeters` directly so the
/// ~20 Hz level ticks re-render only these two bars, not every view watching
/// the session (astar-3e04 — the old whole-popover churn saturated the main
/// thread and beach-balled after hours).
struct VUMetersPane: View {
    let session: CallSession
    let meters: CallMeters

    var body: some View {
        VStack(spacing: 7) {
            // TX = what you transmit: the mic level only while keyed, else floor
            // (the mic stays open for metering, so ungated it never returns to 0).
            LevelMeter(
                label: "TX", db: session.ptt ? meters.txDBHeld : -60, tint: AstarColor.transmit,
                active: session.ptt)
            LevelMeter(
                label: "RX", db: meters.rxDBHeld, tint: AstarColor.receive,
                active: session.receiving)
            // The call-quality line (iax-rxjb): what the receive path is
            // costing right now, directly under the RX meter it explains.
            // AllStarLink and EchoLink only, and only once answered — the formatter
            // owns both gates, shared with the Iced client's twin; this
            // only paints.
            //
            // It WRAPS, and deliberately does not truncate. At the
            // window's 310 pt content minimum this caption has about
            // 247 pt to spend (10 pt of scroll padding and 14 pt of pane
            // padding each side, plus a legacy scroller). Measured in the
            // caption's own monospaced-digit face, the healthy line
            // ("jitter 12 ms · buffer 60 ms · lost 0 · late 0") is about
            // 199-215 pt and fits; append " · underruns 3" and it is
            // 266-289 pt, and a call with real counters
            // ("lost 1234 · late 567 · underruns 89") is over 317 pt.
            //
            // So the overflow case is exactly the case that matters, and
            // TAIL truncation eats it worst-first: the underrun count is
            // the one fact worth putting on screen at all, and it is last.
            // Truncation can also cut a figure mid-digit — "lost 1234"
            // clipped to "lost 12…" is a WRONG NUMBER, the same trap the
            // RTT readout above documents at length.
            //
            // Unlike RTT, this caption owns its whole row: no fixedSize
            // neighbour can squeeze it into a vertical strip of single
            // characters, so wrapping is available and costs nothing but
            // a second line — and vertical space is cheap here, the card
            // sits in a ScrollView.
            if let line = CallQualityLine.text(
                connected: isAnswered, network: session.activeCallNetwork,
                quality: meters.rxQuality)
            {
                Text(line)
                    .font(.astar(.caption, face: .digits))
                    .foregroundStyle(AstarTone.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Call quality")
                    .accessibilityValue(
                        CallQualityLine.spoken(
                            connected: isAnswered, network: session.activeCallNetwork,
                            quality: meters.rxQuality) ?? "")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// Whether a call is actually up. The quality line is gated on this,
    /// not on merely having dialed: a call still ringing has received no
    /// audio, and four zeros under the meters would read as a measurement.
    private var isAnswered: Bool { session.status == .answered }
}

private struct LevelMeter: View {
    let label: String
    let db: Float
    let tint: Color
    let active: Bool

    @ScaledMetric(relativeTo: .caption2) private var labelWidth: CGFloat = 22
    @ScaledMetric(relativeTo: .caption) private var percentWidth: CGFloat = 34

    private var fraction: CGFloat {
        CGFloat(max(0, min(1, (db + 60) / 60)))
    }

    /// The bar's fill as a whole-number percent — derived from the SAME
    /// `fraction` that sizes the bar, so the readout always matches the fill.
    private var percent: Int {
        Int((fraction * 100).rounded())
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.astar(.caption2, .semibold, face: .mono))
                .foregroundStyle(AstarTone.secondary)
                .frame(width: labelWidth, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(AstarColor.track)
                    Capsule()
                        .fill(tint.opacity(active ? 1.0 : 0.7))
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 6)
            // Right-side percent readout — fixed width (monospaced digits, room
            // for "100%") so the bar's trailing edge doesn't jiggle as the value
            // changes. Matches the bar fill exactly (same `fraction`).
            Text("\(percent)%")
                .font(.astar(.caption, face: .digits))
                .foregroundStyle(AstarTone.secondary)
                .frame(width: percentWidth, alignment: .trailing)
        }
        // astar-a9c3 F5: the label, bar, and percent were three separate
        // elements ("TX", then silence over the bar, then "47%") — combine
        // into one so VO reads "TX level, 47 percent" exactly once. The
        // explicit label/value below override the merged children text
        // (rather than stacking on top of it), so nothing doubles up.
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) level")
        .accessibilityValue("\(percent) percent")
    }
}

/// A single tactile dialpad key: a rounded, filled cell that brightens for a
/// beat on tap (the v1 visual feedback). The `*`/`#` keys render a touch
/// larger so the glyphs read cleanly. VoiceOver announces the key label.
struct DialpadKey: View {
    let label: String
    let flashed: Bool
    let enabled: Bool
    let action: () -> Void

    /// The key face. Text fonts draw `*` as a small, raised footnote
    /// glyph, so the asterisk key renders the SF Symbol instead — a
    /// geometrically centered, weight-matched star like a phone pad's
    /// (astar-f3e9). Every other key (including `#`) stays a text glyph.
    @ViewBuilder
    private var face: some View {
        if label == "*" {
            AstarIconView(.asterisk)
                .font(.astar(.title3, .semibold))
        } else {
            Text(label)
                .font(.astar(.title2, .medium, face: .digits))
        }
    }

    /// Room for a digit, which at the largest text sizes is more than the key
    /// has.
    @ScaledMetric(relativeTo: .title2) private var digitHeight: CGFloat = 30

    private var height: CGFloat { max(38, digitHeight) }

    var body: some View {
        Button(action: action) {
            face
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(
                    flashed ? AstarColor.accent.opacity(0.85) : AstarColor.key,
                    in: RoundedRectangle(cornerRadius: AstarRadius.key, style: .continuous)
                )
                .foregroundStyle(flashed ? AstarColor.onFill : AstarColor.primary)
                .overlay(
                    RoundedRectangle(cornerRadius: AstarRadius.key, style: .continuous)
                        .strokeBorder(AstarColor.key, lineWidth: 0.5)
                )
                .contentShape(RoundedRectangle(cornerRadius: AstarRadius.key, style: .continuous))
        }
        .astarButton(.quiet)
        // A finger's reach goes into the gaps between the rows.
        .padding(.vertical, -max(0, AstarMetrics.touchTarget - height) / 2)
        .disabled(!enabled)
        .accessibilityLabel("Key \(label)")
    }
}

extension View {
    /// Subtle rounded panel matching the saved-config cards, so the main page
    /// reads as a stack of cards over the window's blur.
    func mainCard() -> some View {
        background(
            AstarColor.card,
            in: RoundedRectangle(cornerRadius: AstarRadius.card, style: .continuous))
    }
}
