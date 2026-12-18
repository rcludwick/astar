// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import Foundation

    /// Why Continue could not save a network's page. The messages say what to
    /// do, and never hold a password.
    enum WizardNetworkError: Error {
        case needsCallsign
        case echolinkNeedsCallsign
        case echolinkLoggedIn
        case nxdnIDInvalid

        var message: String {
            switch self {
            case .needsCallsign:
                return "Set your callsign first. It is your allstarlink.org login."
            case .echolinkNeedsCallsign:
                return "Type the callsign EchoLink validated, or skip this page."
            case .echolinkLoggedIn:
                return "Log out of EchoLink to change its callsign, or skip this page."
            case .nxdnIDInvalid:
                return "An NXDN ID is a number from \(NxdnID.minimum) to \(NxdnID.maximum)."
            }
        }
    }

    // MARK: - The network pages

    extension SetupWizardModel {
        /// Fill every network page from what is saved, as Settings reads it.
        /// Called by `open()`. Reading the AllStarLink account tells only
        /// whether one is saved; the EchoLink refresh reads callsigns, never
        /// passwords.
        func openNetworkPages() {
            forgetTypedPasswords(except: nil)
            allstarSaved = credentialStore.load() != nil
            allstarTests = SettingsTestRuns()
            let echo = session.echolinkCallsign
            echolinkCallsignDraft = echo.isEmpty ? facts.callsign : echo
            session.refreshEchoLinkSavedCallsigns()
            var dstar = DStarPage.initialChoice(facts: facts)
            if dstar == .software && !vocoders.softwareVocoderCompiled { dstar = .dongle }
            dstarDraft = dstar
            dmrRadioIDDraft = session.dmrRadioID
            dmrSystemChosen = false
            dmrTests = SettingsTestRuns()
            nxdnIDDraft = session.nxdnRadioID
        }

        /// Drop every typed password but the one for `step`'s page, so a
        /// password never outlives the page it was typed on. `nil` drops all.
        func forgetTypedPasswords(except step: WizardStep?) {
            if step != .network(.allstar) {
                allstarPassword = ""
                allstarChanging = false
            }
            if step != .network(.echolink) {
                echolinkPassword = ""
                echolinkChanging = false
            }
            if step != .network(.dmr) {
                dmrPassword = ""
                dmrChanging = false
            }
        }

        /// Continue on a network's page. Each writes only what differs from
        /// what is saved, through `AccountSaving`, as Settings does.
        func saveNetworkPage(_ n: Network) throws {
            switch n {
            case .allstar: try saveAllStarPage()
            case .echolink: try saveEchoLinkPage()
            case .dstar: saveDStarPage()
            case .dmr: try saveDMRPage()
            case .nxdn: try saveNXDNPage()
            case .m17, .ysf, .p25, .hamlink: break
            }
        }

        // MARK: AllStarLink

        /// Whether a Test can run: a callsign to sign in as, and a password,
        /// typed or saved.
        var allstarCanTest: Bool {
            !facts.callsign.isEmpty && (!allstarPassword.isEmpty || allstarSaved)
                && !allstarTests.isBusy
        }

        /// Sign in by `test`'s mode without placing a call. A typed password
        /// is used for this one try and saved nowhere; with nothing typed,
        /// the saved account is tested.
        ///
        /// Both tests reach AllStarLink's sign-in API, which needs no node
        /// number. The node-scraping fallback runs only for an account that
        /// carries a node, and astar stores none, so neither test needs one.
        func runAllStarTest(_ test: AllStarSignIn.ServiceTest) {
            let user = facts.callsign
            guard !user.isEmpty else { return }
            let typed = allstarPassword
            guard typed.isEmpty ? allstarSaved : true else { return }
            guard let ticket = allstarTests.begin(test.mode) else { return }
            let session = self.session
            DispatchQueue.global(qos: .userInitiated).async {
                let result = SettingsTestResult.signIn(
                    Result {
                        typed.isEmpty
                            ? try session.testSignIn(test.mode)
                            : try session.testSignIn(test.mode, user: user, password: typed)
                    })
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.allstarTests.finish(ticket, result) else { return }
                    AccessibilityAnnouncer.post("\(test.name): \(result.text)", priority: .medium)
                }
            }
        }

        private func saveAllStarPage() throws {
            let call = facts.callsign
            guard !call.isEmpty else { throw WizardNetworkError.needsCallsign }
            let wrote = try AccountSaving.saveAllStar(
                password: allstarPassword, callsign: call, store: credentialStore)
            if wrote || !session.hasCredentials {
                session.applyAllStarAccount(credentialStore.load())
            }
            allstarPassword = ""
            allstarChanging = false
            allstarSaved = true
        }

        // MARK: EchoLink

        /// The EchoLink callsign in the field, as EchoLink stores it.
        var echolinkCallsignClean: String {
            echolinkCallsignDraft.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }

        /// Whether the Keychain has a password for the callsign in the field.
        var echolinkSaved: Bool {
            !echolinkCallsignClean.isEmpty
                && session.echolinkHasSavedPassword(callsign: echolinkCallsignClean)
        }

        /// Everything is checked before anything is written, so a refusal
        /// leaves both the callsign and the password as they were. The
        /// password is saved on the session's EchoLink worker, through
        /// `AccountSaving.saveEchoLink`, as Settings saves it.
        private func saveEchoLinkPage() throws {
            let call = echolinkCallsignClean
            guard !call.isEmpty else { throw WizardNetworkError.echolinkNeedsCallsign }
            let typed = echolinkPassword
            let hasTyped = !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasTyped || echolinkSaved else { throw AccountSaving.SaveError.noPassword }
            if call != session.echolinkCallsign {
                guard session.echolinkCallsignEditable else {
                    throw WizardNetworkError.echolinkLoggedIn
                }
                session.setEchoLinkCallsign(call)
            }
            if hasTyped { session.echolinkSavePassword(typed, callsign: call) }
            echolinkPassword = ""
            echolinkChanging = false
        }

        // MARK: D-Star

        /// Through `VocoderSettings`, so the station hears the change as it
        /// does from Settings, and then `AccountSaving`, which writes the
        /// choice even when it is already the one in force: that write is
        /// what makes D-Star set up.
        private func saveDStarPage() {
            vocoders.setDStarVocoder(dstarDraft)
            AccountSaving.saveDStar(dstarDraft, defaults: defaults)
        }

        // MARK: DMR

        /// Pick the network the page opens on, once per run: the first with a
        /// saved password.
        func chooseInitialDMRSystem(_ choices: [DmrPage.Choice]) {
            guard !dmrSystemChosen else { return }
            dmrSystemChosen = true
            dmrSystem = DmrPage.initialSystem(
                choices: choices, saved: facts.dmrSystemsWithPassword)
        }

        /// Whether the selected DMR network has a password saved.
        var dmrSaved: Bool { facts.dmrSystemsWithPassword.contains(dmrSystem) }

        /// Log in to the selected network as the ID in the field, then leave.
        /// A typed password is used for this one login and saved nowhere.
        func runDMRTest(host: String, port: UInt16) {
            let system = dmrSystem
            let typed = dmrPassword
            let radioID = dmrRadioIDDraft
            guard !typed.isEmpty || dmrSaved else { return }
            guard let ticket = dmrTests.begin(system) else { return }
            let session = self.session
            DispatchQueue.global(qos: .userInitiated).async {
                let result = SettingsTestResult.dmrLogin(
                    Result {
                        try session.testDMRLogin(
                            system: system, host: host, port: port, typedPassword: typed,
                            radioID: radioID)
                    })
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.dmrTests.finish(ticket, result) else { return }
                    AccessibilityAnnouncer.post(result.text, priority: .medium)
                }
            }
        }

        /// Saves the radio ID and, when one was typed, the password for the
        /// selected network. Either may be left for later: the Ready page
        /// then says DMR is not set up.
        private func saveDMRPage() throws {
            try AccountSaving.saveDMR(
                radioID: dmrRadioIDDraft, system: dmrSystem,
                password: dmrPassword.isEmpty ? nil : dmrPassword, session: session,
                store: dmrStore)
            dmrRadioIDDraft = session.dmrRadioID
            dmrPassword = ""
            dmrChanging = false
        }

        // MARK: NXDN

        private func saveNXDNPage() throws {
            let id = nxdnIDDraft.trimmingCharacters(in: .whitespaces)
            if !id.isEmpty, NxdnID.value(id) == nil { throw WizardNetworkError.nxdnIDInvalid }
            AccountSaving.saveNXDN(id: id, session: session)
            nxdnIDDraft = session.nxdnRadioID
        }
    }
#endif
