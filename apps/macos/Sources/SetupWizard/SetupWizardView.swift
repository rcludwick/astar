// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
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
                Button {
                    model.leave()
                } label: {
                    Label("Leave setup", systemImage: "chevron.left")
                        .labelStyle(.iconOnly)
                        .frame(width: 22, height: 22)  // full hit area, no clip
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)  // Escape leaves
                .help("Leave setup. What you saved stays saved.")
                Text("Set up astar").font(.headline)
                Spacer(minLength: 8)
                if let progress = model.progressText {
                    Text(progress)
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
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
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("Back") { model.back() }
                        .keyboardShortcut("[", modifiers: .command)
                        .disabled(!model.canGoBack)
                        .help("The previous step (⌘[)")
                    Spacer(minLength: 8)
                    if model.current == .ready {
                        Button("Start using astar") { model.finish() }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                            .help("Close setup and show the dial card. Nothing connects.")
                    } else {
                        Button("Skip") { model.skipStep() }
                            .help("Go on without saving this step")
                        Button("Continue") { model.continueStep() }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                            .help("Save this step and go on")
                    }
                }
                .controlSize(.large)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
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
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
#endif
