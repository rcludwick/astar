// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import SwiftUI

    /// Step 1: the operator's callsign, the same one Settings → Operator
    /// edits. Continue saves it, and the AllStarLink login follows it.
    struct WizardCallsignStep: View {
        @Bindable var model: SetupWizardModel
        @FocusState private var fieldFocused: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: WizardStep.callsign.title,
                    explanation:
                        "The callsign on your amateur radio licence. M17, D-Star, System "
                        + "Fusion and NXDN send it on the air, and it is your AllStarLink login.")

                TextField("Callsign", text: $model.callsignDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3.monospaced())
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    // Callsigns go out upper case; correcting as you type
                    // beats correcting you afterwards.
                    .onChange(of: model.callsignDraft) { value in
                        let upper = value.uppercased()
                        if upper != value { model.callsignDraft = upper }
                    }
                    .accessibilityLabel("Your callsign")

                Label {
                    Text(
                        "You need an amateur radio licence to transmit. Listening needs none. "
                            + "If you skip this, each network that needs a callsign says so on "
                            + "its own page.")
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .onAppear { fieldFocused = true }
        }
    }
#endif
