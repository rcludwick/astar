// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The one dongle page, shared by every ticked network that needs an AMBE
/// vocoder stick. It draws the shared stick list: the sticks already in
/// use, and each plugged-in stick with its own **Use This Stick** button
/// where the user must confirm it is not a radio cable. A xombe stick is
/// trusted as soon as it is plugged in.
///
/// The list refreshes every 2 seconds while the page is up, from the USB
/// listing alone, which opens nothing; only a stick that may be trusted
/// without a click, or one the user clicks, is opened. A stick trusted
/// here is saved at once, so Skip never undoes it.
struct WizardDongleStep: View {
    @Bindable var model: SetupWizardModel

    private var vocoders: VocoderSettings { model.vocoders }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WizardStepHeader(
                title: "Your dongle",
                explanation:
                    "To use \(needingNames), you need an AMBE vocoder stick, such as a "
                    + "DVstick 30, DVstick 33, ThumbDV or xombe stick. Plug it in and it appears here.")

            if vocoders.trusted.isEmpty && vocoders.addableCandidates.isEmpty {
                emptyState
            }
            VocoderStickList(allowsRemove: false, onTick: { model.refreshFacts() })
                .environment(vocoders)

            Label {
                Text(
                    "astar opens only the sticks marked in use. Remove one in Settings, under "
                        + "Hardware."
                )
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                AstarIconView(.lockShield)
            }
            .font(.astar(.caption))
            .foregroundStyle(AstarTone.secondary)
        }
    }

    /// The ticked networks this page is for, by name.
    private var needingNames: String {
        let names = NetworkReadiness.offered(facts: model.facts)
            .filter { model.ticked.contains($0) && NetworkReadiness.needsDongle($0, facts: model.facts) }
            .map(\.wizardName)
        switch names.count {
        case 0: return "DMR, NXDN or System Fusion"
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " or " + names.last!
        }
    }

    private var emptyState: some View {
        HStack(alignment: .top, spacing: 10) {
            AstarIconView(.memoryChip)
                .font(.astar(.title2))
                .foregroundStyle(AstarTone.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("No dongle found yet")
                    .font(.astar(.callout, .medium))
                Text("You can skip this and set one up later in Settings.")
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AstarColor.card,
            in: RoundedRectangle(cornerRadius: AstarRadius.card, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
