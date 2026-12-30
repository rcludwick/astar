// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

/// The Send Picture card under the call card. It offers the button, then
/// follows the picture going out, then says for a few seconds how it
/// ended. It is a card of its own rather than part of the received-picture
/// panel, so that Stop can be reached while a picture is coming in.
///
/// It draws nothing at all while sending is not on offer. An open sheet
/// keeps it: if the call ends with the sheet up, the sheet stays and says
/// so, instead of vanishing with the image the person chose.
struct SstvSendCard: View {
    @Environment(CallSession.self) private var session
    /// The open sheet's model. A new one for each time it is opened,
    /// because a closed one stays closed.
    @State private var sheet: SstvSendSheet?

    /// Whether the card may be drawn at all. A phone has no control that
    /// reaches Send Picture, so it never is there, whatever the setting says.
    static func isShown(sendPictureCapable: Bool, sendShown: Bool) -> Bool {
        sendPictureCapable && sendShown
    }

    var body: some View {
        let availability = session.sstvSendAvailability
        if availability != .hidden || session.sstvOutgoing != nil || sheet != nil {
            VStack(alignment: .leading, spacing: 8) {
                header
                if let outgoing = session.sstvOutgoing {
                    if outgoing.inProgress {
                        sending(outgoing)
                    } else {
                        ended(outgoing)
                    }
                } else {
                    offer(availability)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Send an SSTV picture")
            .sheet(item: $sheet) { sheet in
                SstvSendSheetView(sheet: sheet) { self.sheet = nil }
            }
            // Settings opened from the menu takes the whole pane away,
            // and the sheet with it.
            .onDisappear {
                sheet?.close()
                sheet = nil
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            AstarIconView(.pictures)
                .foregroundStyle(AstarTone.secondary)
                .accessibilityHidden(true)
            Text("SSTV")
                .font(.astar(.callout, .semibold))
            ExperimentalBadge()
        }
    }

    // MARK: - What the card says

    private func offer(_ availability: SstvSendAvailability) -> some View {
        HStack(spacing: 8) {
            Button("Send Picture…") { sheet = SstvSendSheet(session: session) }
                .astarButton()
                .disabled(availability != .available)
                .help("Choose an image to send on this call")
                .accessibilityHint(reason(availability) ?? "Opens a sheet to choose an image")
            if let reason = reason(availability) {
                Text(reason)
                    .font(.astar(.callout))
                    .foregroundStyle(AstarTone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: Self.rowHeight)
    }

    private func reason(_ availability: SstvSendAvailability) -> String? {
        if case .blocked(let reason) = availability { return reason }
        return nil
    }

    private func sending(_ outgoing: SstvOutgoing) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(SstvSendText.progress(outgoing))
                    .font(.astar(.callout))
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    session.stopPicture()
                } label: {
                    Label("Stop", icon: .stop)
                }
                .astarButton()
                .help("Stop sending and unkey the transmitter")
                .accessibilityLabel("Stop sending the picture")
            }
            .frame(minHeight: Self.rowHeight)
            bar(outgoing.fraction)
                .accessibilityElement()
                .accessibilityLabel("Picture sent so far")
                .accessibilityValue("\(Int((outgoing.fraction * 100).rounded())) percent")
        }
    }

    /// Drawn like the level meters above it. The system's progress bar
    /// turns grey whenever another app is in front, which is most of the
    /// time during a call, and is then hard to make out on the card.
    private func bar(_ fraction: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(AstarColor.track)
                Capsule().fill(AstarColor.accent)
                    .frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 6)
    }

    private func ended(_ outgoing: SstvOutgoing) -> some View {
        HStack(spacing: 6) {
            if case .ended(let end, _) = outgoing.phase {
                AstarIconView(Self.icon(end))
                    .foregroundStyle(Self.tint(end))
                    .accessibilityHidden(true)
            }
            Text(SstvSendText.progress(outgoing))
                .font(.astar(.callout))
        }
        .frame(minHeight: Self.rowHeight)
    }

    /// The height of a row with a button in it, kept by the rows without
    /// one so the card does not shrink for the few seconds they show.
    private static let rowHeight = AstarMetrics.buttonHeight

    private static func icon(_ end: PictureEnd) -> AstarIcon {
        switch end {
        case .sent: return .success
        case .cancelled: return .stopCircle
        case .timedOut: return .noticeCircleFill
        case .callEnded: return .callEnded
        }
    }

    private static func tint(_ end: PictureEnd) -> Color {
        switch end {
        case .sent: return AstarColor.good
        case .cancelled: return AstarColor.secondary
        case .timedOut, .callEnded: return AstarColor.warn
        }
    }
}

/// The small "Experimental" tag on everything that sends a picture.
/// Sending is new and has had little use on real nodes, so the app says so
/// wherever a person turns it on or starts it.
struct ExperimentalBadge: View {
    var body: some View {
        Text("Experimental")
            .font(.astar(.caption2, .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            // Black on orange, as the gallery's Partial tag: about 9:1
            // in both appearances.
            .background(AstarColor.warn, in: Capsule())
            .foregroundStyle(AstarColor.onWarn)
            .fixedSize()
            .help("Sending pictures is experimental: new, and little used on real nodes yet")
    }
}
