// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import SwiftUI

    /// The page for one ticked network that needs more than a callsign:
    /// AllStarLink, EchoLink, D-Star, DMR or NXDN. Each page's Continue saves
    /// through `AccountSaving`, as Settings does; a typed password is saved
    /// only then, and a Test tries it without saving it.
    struct WizardNetworkPage: View {
        @Bindable var model: SetupWizardModel
        let network: Network

        var body: some View {
            switch network {
            case .allstar: WizardAllStarPage(model: model)
            case .echolink: WizardEchoLinkPage(model: model)
            case .dstar: WizardDStarPage(model: model)
            case .dmr: WizardDMRPage(model: model)
            case .nxdn: WizardNXDNPage(model: model)
            default:
                WizardStepHeader(
                    title: network.wizardName,
                    explanation: "Nothing more is needed. Continue to the next step.")
            }
        }
    }

    // MARK: - AllStarLink

    private struct WizardAllStarPage: View {
        @Bindable var model: SetupWizardModel

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: Network.allstar.wizardName,
                    explanation:
                        "astar signs in to allstarlink.org with your callsign and the "
                        + "website’s password, so you can connect to AllStarLink nodes.")

                WizardNeedsLine(
                    text: "Needs a free allstarlink.org account.",
                    link: ("Get an account", AboutLinks.allstarlinkSite))

                WizardSignsInAs(model: model, callsign: model.facts.callsign) {
                    "Set your callsign first. It is your allstarlink.org login."
                }

                WizardPasswordField(
                    label: "allstarlink.org password",
                    accessibilityLabel: "Your allstarlink.org password",
                    saved: model.allstarSaved,
                    password: $model.allstarPassword,
                    changing: $model.allstarChanging,
                    note: "Your website password, not a node’s secret.")

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(AllStarSignIn.tests, id: \.mode) { test in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(test.name)
                                .font(.callout)
                                .frame(width: 104, alignment: .leading)
                            SettingsTestControl(
                                accessibilityLabel: "Test \(test.name) sign-in",
                                isRunning: model.allstarTests.isRunning(test.mode),
                                result: model.allstarTests.result(test.mode),
                                isEnabled: model.allstarCanTest,
                                help: test.help,
                                action: { model.runAllStarTest(test) })
                        }
                    }
                    Text(testCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    extension WizardAllStarPage {
        fileprivate var testCaption: String {
            if !model.allstarPassword.isEmpty {
                return "Test tries what you typed without saving it. Continue saves it in "
                    + "the Keychain."
            }
            if model.allstarSaved { return "Test tries the saved password. Nothing connects." }
            return "Type the password to test it. Nothing is saved until you press Continue."
        }
    }

    // MARK: - EchoLink

    private struct WizardEchoLinkPage: View {
        @Bindable var model: SetupWizardModel

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: Network.echolink.wizardName,
                    explanation:
                        "Talk to EchoLink stations and conferences. EchoLink checks your "
                        + "licence before your callsign can log in.")

                WizardNeedsLine(
                    text: "Needs a callsign validated by EchoLink.",
                    link: ("How to validate", AboutLinks.echolinkValidation))

                WizardTextField(
                    label: "EchoLink callsign", text: $model.echolinkCallsignDraft,
                    accessibilityLabel: "EchoLink callsign", upperCase: true,
                    monospaced: true)

                WizardPasswordField(
                    label: "EchoLink password",
                    accessibilityLabel: "EchoLink password",
                    saved: model.echolinkSaved,
                    password: $model.echolinkPassword,
                    changing: $model.echolinkChanging,
                    note: nil)

                WizardWarningBox(
                    systemImage: "lock.open",
                    text:
                        "EchoLink sends this password unencrypted. Use one you use nowhere "
                        + "else.")

                Text(
                    "Continue saves it in the Keychain. astar doesn’t log in now: use Log in "
                        + "on the dial card when you want EchoLink."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - D-Star

    private struct WizardDStarPage: View {
        @Bindable var model: SetupWizardModel

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: Network.dstar.wizardName,
                    explanation:
                        "D-Star’s voice needs a vocoder: software on this Mac, or a dongle "
                        + "plugged into it.")

                VStack(spacing: 0) {
                    WizardChoiceRow(
                        title: "Software, on this Mac",
                        detail: model.vocoders.softwareVocoderCompiled
                            ? "Bruce Perens’ D-Star vocoder. No stick needed."
                            : "This build of astar doesn’t include the software vocoder.",
                        isSelected: model.dstarDraft == .software,
                        isEnabled: model.vocoders.softwareVocoderCompiled
                    ) { model.dstarDraft = .software }
                    Divider().padding(.leading, 34)
                    WizardChoiceRow(
                        title: "A dongle",
                        detail: model.facts.trustedDongles.isEmpty
                            ? "A DVstick 30, DVstick 33 or ThumbDV. You add it on the next page."
                            : "Uses the dongle you added.",
                        isSelected: model.dstarDraft == .dongle, isEnabled: true
                    ) { model.dstarDraft = .dongle }
                    if model.facts.dstarChoiceSaved == .vocals {
                        Divider().padding(.leading, 34)
                        WizardChoiceRow(
                            title: "Keep the vocals vocoder",
                            detail: "The experimental vocoder Settings has chosen.",
                            isSelected: model.dstarDraft == .vocals, isEnabled: true
                        ) { model.dstarDraft = .vocals }
                    }
                }
                .background(
                    Color.secondary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                if DStarPage.startedOnSoftwareForNoDongle(facts: model.facts),
                    model.dstarDraft == .software
                {
                    Label {
                        Text(
                            "No dongle has been added, so D-Star starts on Software. You can "
                                + "switch in Settings, under Vocoders."
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - DMR

    private struct WizardDMRPage: View {
        @Bindable var model: SetupWizardModel
        @Environment(ReflectorDirectory.self) private var reflectors

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: Network.dmr.wizardName,
                    explanation:
                        "Listen to DMR talkgroups. DMR needs a dongle, your radio ID, and the "
                        + "password each DMR network gives you.")

                WizardNeedsLine(
                    text: "Listen only. Needs a dongle and a radio ID.",
                    link: ("Get a radio ID", AboutLinks.radioIDSite))

                VStack(alignment: .leading, spacing: 4) {
                    WizardTextField(
                        label: "DMR radio ID", text: $model.dmrRadioIDDraft,
                        accessibilityLabel: "Your DMR radio ID", upperCase: false,
                        monospaced: true)
                    Text(radioIDCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("DMR network").font(.callout.weight(.medium))
                    Picker("DMR network", selection: $model.dmrSystem) {
                        ForEach(groupedChoices, id: \.0) { group, items in
                            Section(group) {
                                ForEach(items) { choice in
                                    Text(pickerLabel(choice)).tag(choice.slug)
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("Which DMR network the password is for")
                    if !otherSaved.isEmpty {
                        Label(
                            "Also saved: \(otherSaved.joined(separator: ", ")).",
                            systemImage: "key.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

                WizardPasswordField(
                    label: "Password for \(selectedName)",
                    accessibilityLabel: "Password for \(selectedName)",
                    saved: model.dmrSaved,
                    password: $model.dmrPassword,
                    changing: $model.dmrChanging,
                    note: "Each DMR network issues its own. TGIF’s is on its User Security page.")

                VStack(alignment: .leading, spacing: 4) {
                    SettingsTestControl(
                        accessibilityLabel: "Test the password for \(selectedName)",
                        isRunning: model.dmrTests.isRunning(model.dmrSystem),
                        result: model.dmrTests.result(model.dmrSystem),
                        isEnabled: testProblem == nil && !model.dmrTests.isBusy,
                        help: testProblem ?? DmrTestButton.help,
                        action: {
                            if let address { model.runDMRTest(host: address.host, port: address.port) }
                        })
                    Text(testProblem ?? "Test logs in and straight out. Nothing is saved.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onAppear { model.chooseInitialDMRSystem(choices) }
        }

        private var choices: [DmrPage.Choice] {
            DmrPage.choices(
                entries: reflectors.entries, consented: model.session.brandmeisterConsent,
                saved: model.facts.dmrSystemsWithPassword)
        }

        private var groupedChoices: [(String, [DmrPage.Choice])] {
            var order: [String] = []
            var byGroup: [String: [DmrPage.Choice]] = [:]
            for choice in choices {
                if byGroup[choice.group] == nil { order.append(choice.group) }
                byGroup[choice.group, default: []].append(choice)
            }
            return order.map { ($0, byGroup[$0] ?? []) }
        }

        private func pickerLabel(_ choice: DmrPage.Choice) -> String {
            model.facts.dmrSystemsWithPassword.contains(choice.slug)
                ? "\(choice.name) (password saved)" : choice.name
        }

        private var selectedName: String {
            choices.first { $0.slug == model.dmrSystem }?.name
                ?? DmrSystemCatalog.label(forSlug: model.dmrSystem)
        }

        /// The other networks with a saved password, by name.
        private var otherSaved: [String] {
            choices.filter {
                $0.slug != model.dmrSystem && model.facts.dmrSystemsWithPassword.contains($0.slug)
            }.map(\.name)
        }

        private var radioIDCaption: String {
            let id = model.dmrRadioIDDraft
            if !id.isEmpty && !RadioID.isPlausible(id) {
                return "A registered ID is at least \(RadioID.minPlausibleDigits) digits."
            }
            return "Your ID from radioid.net. DMR addresses radios by number, not callsign."
        }

        private var address: (host: String, port: UInt16)? {
            DmrTestAddress.resolve(system: model.dmrSystem, entries: reflectors.entries)
        }

        private var testProblem: String? {
            if let problem = DmrTestButton.problem(
                radioID: model.dmrRadioIDDraft, hasAddress: address != nil)
            {
                return problem
            }
            if model.dmrPassword.isEmpty && !model.dmrSaved { return "Type the password first." }
            return nil
        }
    }

    // MARK: - NXDN

    private struct WizardNXDNPage: View {
        @Bindable var model: SetupWizardModel

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: Network.nxdn.wizardName,
                    explanation:
                        "Listen to NXDN talkgroups. NXDN needs a dongle and your NXDN ID.")

                WizardNeedsLine(text: "Listen only. Needs a dongle and an NXDN ID.", link: nil)

                VStack(alignment: .leading, spacing: 4) {
                    WizardTextField(
                        label: "NXDN ID", text: $model.nxdnIDDraft,
                        accessibilityLabel: "Your NXDN ID", upperCase: false, monospaced: true)
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        private var caption: String {
            let id = model.nxdnIDDraft.trimmingCharacters(in: .whitespaces)
            if !id.isEmpty, NxdnID.value(id) == nil {
                return "An NXDN ID is a number from \(NxdnID.minimum) to \(NxdnID.maximum)."
            }
            return "Your NXDN station number. It is not your DMR radio ID, which is too long "
                + "for NXDN."
        }
    }

    // MARK: - Pieces

    /// The line that says what a network needs, with a link to get it.
    private struct WizardNeedsLine: View {
        let text: String
        let link: (String, URL)?

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text(text).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "checklist")
                }
                .font(.callout)
                if let link {
                    Link(link.0, destination: link.1)
                        .font(.callout)
                        .help(link.1.absoluteString)
                        .padding(.leading, 26)
                }
            }
        }
    }

    /// Which callsign a page signs in as, or, with none set, what to do.
    private struct WizardSignsInAs: View {
        let model: SetupWizardModel
        let callsign: String
        let missing: () -> String

        var body: some View {
            if callsign.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(missing(), systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.wizardWarn)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Set your callsign") { model.go(to: .callsign) }
                        .controlSize(.small)
                }
            } else {
                Text("Signs in as \(callsign), your callsign.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A labelled text field, the label above it so it fits at 310 points.
    private struct WizardTextField: View {
        let label: String
        @Binding var text: String
        let accessibilityLabel: String
        let upperCase: Bool
        let monospaced: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.callout.weight(.medium))
                TextField("", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .font(monospaced ? .body.monospaced() : .body)
                    .autocorrectionDisabled()
                    .accessibilityLabel(accessibilityLabel)
                    .onChange(of: text) { value in
                        guard upperCase else { return }
                        let upper = value.uppercased()
                        if upper != value { text = upper }
                    }
            }
        }
    }

    /// A password: "Saved in the Keychain" with **Change** when one is saved,
    /// and a secure field otherwise. A saved password is never shown or read
    /// back into the field.
    struct WizardPasswordField: View {
        let label: String
        let accessibilityLabel: String
        let saved: Bool
        @Binding var password: String
        @Binding var changing: Bool
        let note: String?

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.callout.weight(.medium))
                if saved && !changing {
                    HStack(spacing: 8) {
                        Label("Saved in the Keychain", systemImage: "key.fill")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("Change") { changing = true }
                            .controlSize(.small)
                            .accessibilityLabel("Change the \(label)")
                    }
                    .padding(.vertical, 2)
                } else {
                    SecureField(saved ? "New password" : "", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.password)
                        .privacySensitive()
                        .accessibilityLabel(accessibilityLabel)
                    if saved {
                        Button("Keep the saved password") {
                            password = ""
                            changing = false
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// An orange box with one warning in it.
    private struct WizardWarningBox: View {
        let systemImage: String
        let text: String

        var body: some View {
            Label {
                Text(text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(.wizardWarn)
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.orange.opacity(0.10),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
#endif
