// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The setup wizard's pane: a header that says how far along you are, the
/// current step, and Back, Skip and Continue at the bottom.
///
/// From the keyboard: Return is Continue (or **Start using astar** on the
/// last page), ⌘[ is Back, and Escape leaves the wizard, to Settings when
/// it was opened from there and to the dial card at the first launch.
struct SetupWizardView: View {
    @Bindable var model: SetupWizardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                stepContent
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
            }
            // A new step starts at the top, not where the last one was
            // scrolled to.
            .id(model.current)
            Divider()
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            PaneBackButton(label: "Leave setup") { model.leave() }
                .keyboardShortcut(.cancelAction)  // Escape leaves
                .help("Leave setup. What you saved stays saved.")
            Text("Set up astar").font(.astar(.headline))
            Spacer(minLength: 8)
            if let progress = model.progressText {
                Text(progress)
                    .font(.astar(.callout))
                    .monospacedDigit()
                    .foregroundStyle(AstarTone.secondary)
            }
        }
        .padding(.horizontal, AstarSpace.paneH)
        .padding(.vertical, PaneBackButton.headerEdge)
    }

    @ViewBuilder
    private var stepContent: some View {
        switch model.current {
        case .callsign: WizardCallsignStep(model: model)
        case .sound: WizardSoundStep(model: model)
        case .pushToTalk: WizardPushToTalkStep(model: model)
        case .networks: WizardNetworksStep(model: model)
        case .network(let n): WizardNetworkPage(model: model, network: n)
        case .dongles: WizardDongleStep(model: model)
        case .ready: WizardReadyStep(model: model)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.saveError {
                Label(error, icon: .warningFill)
                    .font(.astar(.callout))
                    .foregroundStyle(AstarColor.badText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // On one line, or at large text with the way on below the rest.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    backButton
                    Spacer(minLength: 8)
                    skipButton
                    goOnButton
                }
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        backButton
                        Spacer(minLength: 8)
                        skipButton
                    }
                    goOnButton
                }
            }
        }
        .padding(.horizontal, AstarSpace.paneH)
        .padding(.vertical, 12)
    }

    private var backButton: some View {
        Button("Back") { model.back() }
            .astarButton()
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!model.canGoBack)
            .help("The previous step (⌘[)")
    }

    @ViewBuilder
    private var skipButton: some View {
        if model.current != .ready {
            Button("Skip") { model.skipStep() }
                .astarButton()
                .help("Go on without saving this step")
        }
    }

    @ViewBuilder
    private var goOnButton: some View {
        if model.current == .ready {
            Button("Start using astar") { model.finish() }
                .astarButton(.prominent)
                .keyboardShortcut(.defaultAction)
                .help("Close setup and show the dial card. Nothing connects.")
        } else {
            Button("Continue") { model.continueStep() }
                .astarButton(.prominent)
                .keyboardShortcut(.defaultAction)
                .help("Save this step and go on")
        }
    }
}

/// A step's title and its one short explanation. Every step page starts
/// with one, so the title is a VoiceOver heading on every page.
struct WizardStepHeader: View {
    let title: String
    let explanation: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.astar(.title2, .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(explanation)
                .font(.astar(.callout))
                .foregroundStyle(AstarTone.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
