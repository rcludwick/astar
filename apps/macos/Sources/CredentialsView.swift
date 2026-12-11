// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

/// AllStar account credentials for the WebTransceiver (WT) path (au-dee9).
///
/// The WT token mint logs into the **AllStarLink web portal** (`login.php`) with
/// your callsign + **account password**, then fetches a transceiver token. Per
/// astar `PortalCredentials`, the password is the *portal ACCOUNT password —
/// NOT the node's IAX secret*.
///
/// **There is no callsign field here (astar-d3e6).** Your allstarlink.org login
/// *is* your callsign, and astar already has one — the Operator section at the
/// top of Settings. A second box for the same fact is a way to get them out of
/// step, not a feature.
///
/// **There is no node number field either.** The token comes from AllStarLink's
/// documented API (`POST /api/v2/auth-wt-legacy`, username + password), which
/// needs no node. The field went, came back for a day while the engine still
/// scraped the portal's transceiver page (which does need an owned node), and
/// went again on 2026-09-09 once the API path shipped, and this time the app
/// stores no node at all (`Credentials` lost the property; an older Keychain
/// blob's `portalNode` key is simply ignored on read). The engine keeps its
/// legacy scrape as a fallback for configs that carry a node — none written
/// by this app do, so from here the API is the only path. So this panel owns
/// one field: Account password → portalPass. `portalUser` is written from
/// `session.operatorCallsign`, and kept in step when that changes.
///
/// The password lives only in the Keychain, is consumed into `StationConfig` at
/// station build, and is never pre-filled or logged. It is read back out only to
/// write it straight in again when the callsign changes — asking someone to
/// retype a password because they fixed a typo in their callsign would be
/// theatre, not security.
struct CredentialsView: View {
    @Environment(CallSession.self) private var session
    private let store: CredentialStore

    @State private var accountPassword = ""
    @State private var saved = false
    @State private var message: String?
    /// Debounces autosave so we persist (and rebuild the station) once you stop
    /// typing, not on every keystroke.
    @State private var saveTask: Task<Void, Never>?
    /// The two sign-in tests: which runs, and what each found.
    @State private var tests: SettingsTestRuns<PortalAuth>
    /// Gates the destructive "Clear" action behind a confirmation.
    @State private var confirmingClear = false
    /// The Advanced disclosure (sign-in method), folded by default.
    @State private var showAdvanced = false
    /// Draws Advanced open for the offscreen picture check, which cannot
    /// click it. Always false in the app.
    @Environment(\.signInAdvancedOpen) private var advancedHeldOpen

    /// The app takes both defaults. The offscreen picture check hands in an
    /// account held in memory, and finished tests to draw.
    init(
        store: CredentialStore = KeychainCredentialStore(),
        tests: SettingsTestRuns<PortalAuth> = SettingsTestRuns()
    ) {
        self.store = store
        _tests = State(initialValue: tests)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AllStarLink account").font(.subheadline.weight(.semibold))

            // What it costs you to leave this blank (astar-4e8a). The red field
            // below says the password is missing; this says what that means.
            if CredentialsValidation.showsAllStarUnavailable(hasCredentials: saved) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(CredentialsValidation.allStarUnavailable)
                            .font(.caption.weight(.medium))
                        Text(CredentialsValidation.allStarUnavailableDetail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(8)
                .background(
                    Color.orange.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                // One announcement, not three fragments.
                .accessibilityElement(children: .combine)
            }
            Text(
                saved
                    ? "Saved. Toggle “Use my account” when you dial for an authenticated WebTransceiver connection."
                    : "Sign in with your allstarlink.org account to dial via the WebTransceiver. Changes save automatically."
            )
            .font(.caption2)
            .foregroundStyle(.secondary)

            // Which callsign this signs in as, since the field is no longer
            // here to answer that (astar-d3e6). Silent coupling is the failure
            // mode to avoid: an account quietly logging in under a callsign the
            // operator can't see is worse than one more line of caption.
            if loginCallsign.isEmpty {
                Label(
                    "Set your callsign in Operator above — it is your "
                        + "allstarlink.org login.",
                    systemImage: "arrow.up"
                )
                .font(.caption2)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Signs in as \(loginCallsign), the callsign in Operator above.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsField("Password") {
                // The placeholder is the one hint a label cannot carry: an
                // empty box here means "unchanged", not "blank", because astar
                // never pre-fills a saved password.
                SecureField(saved ? "Re-enter to change" : "", text: $accountPassword)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Your allstarlink.org account password")
                    // Red outline when the password is missing or the portal
                    // rejected it (astar-4e8a). An overlay rather than a
                    // background so the native field keeps its focus ring.
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(Color.red, lineWidth: passwordStatus.isInvalid ? 1.5 : 0)
                    )
                    .animation(.easeInOut(duration: 0.15), value: passwordStatus)
                    .accessibilityValue(passwordStatus.message ?? "")
            }
            // The reason replaces the standing hint while something is wrong —
            // two captions stacked under one field is noise, and the red one is
            // the one that matters.
            if let problem = passwordStatus.message {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                    .settingsCaptionIndent()
            } else {
                Text("Your allstarlink.org account password — not the node’s IAX secret.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .settingsCaptionIndent()
            }

            // One row per sign-in AllStarLink offers, whichever of them calls
            // are set to use: a test says whether that one works.
            if saved {
                ForEach(AllStarSignIn.tests, id: \.mode) { test in
                    SettingsField(test.name) {
                        SettingsTestControl(
                            accessibilityLabel: "Test \(test.name) sign-in",
                            isRunning: tests.isRunning(test.mode),
                            result: tests.result(test.mode),
                            isEnabled: !tests.isBusy && !loginCallsign.isEmpty,
                            help: test.help,
                            action: { run(test) })
                    }
                }
            }

            HStack(spacing: 10) {
                if saved {
                    Button("Clear", role: .destructive) { confirmingClear = true }
                        .buttonStyle(.bordered)
                }
                if let message {
                    Text(message).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }

            advancedSection
        }
        .onAppear(perform: loadExisting)
        // The callsign lives in another view on this same pane, so editing it
        // there has to reach the Keychain copy here — otherwise a saved account
        // keeps signing in under the old one for as long as nobody retypes a
        // password. `scheduleSave` debounces, so this is not per-keystroke.
        .onChange(of: session.operatorCallsign) { _ in scheduleSave() }
        .onChange(of: accountPassword) { _ in scheduleSave() }
        // Don't keep the secret in memory once you leave the panel; it's already
        // in the Keychain. Re-entry is required to change it again (we never
        // pre-fill the password).
        .onDisappear {
            accountPassword = ""
            saveTask?.cancel()
            saveTask = nil
        }
        .confirmationDialog(
            "Remove your AllStarLink account?",
            isPresented: $confirmingClear, titleVisibility: .visible
        ) {
            Button("Clear account", role: .destructive, action: clear)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This deletes your saved password from the Keychain. Your callsign stays — it is not part of this account."
            )
        }
    }

    /// Advanced: how astar signs in to AllStarLink. Folded, because the
    /// default (WebTransceiver, then AppAuth) is right for nearly everyone
    /// until AllStarLink retires WebTransceiver sign-in.
    private var advancedSection: some View {
        DisclosureGroup(
            "Advanced",
            isExpanded: Binding(
                get: { showAdvanced || advancedHeldOpen },
                set: { showAdvanced = $0 })
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(
                    "Sign-in method",
                    selection: Binding(
                        get: { session.signInMethod },
                        set: { session.setSignInMethod($0) })
                ) {
                    ForEach(PortalAuth.allCases, id: \.self) { method in
                        Text(AllStarSignIn.label(method)).tag(method)
                    }
                }
                .help("Which AllStarLink sign-in astar uses for each call")
                Text(AllStarSignIn.retirementNote)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 6)
        }
        .font(.callout)
    }

    /// How to draw the password field (astar-4e8a). `saved` is what keeps a
    /// working account from being flagged: astar never pre-fills the password, so
    /// a blank box there means "unchanged", not "missing".
    private var passwordStatus: CredentialFieldStatus {
        CredentialsValidation.password(
            text: accountPassword,
            hasSavedCredentials: saved,
            portalRejected: tests.credentialsRefused)
    }

    /// The callsign this account signs in with — the one and only one astar
    /// holds, from the Operator section above.
    private var loginCallsign: String {
        session.operatorCallsign.trimmingCharacters(in: .whitespaces)
    }

    /// A new account needs both. An existing one needs only what changed:
    /// the stored password stands in for itself, so correcting a callsign does
    /// not send anyone hunting for their password.
    private var canSave: Bool {
        !loginCallsign.isEmpty && (!accountPassword.isEmpty || saved)
    }

    private func loadExisting() {
        saved = store.load() != nil
    }

    /// Autosave: persist ~0.7 s after the last edit, once all fields are present.
    private func scheduleSave() {
        message = nil
        // The callsign or password changed: what a test found, or is about to
        // find, is about the old one.
        tests.inputsChanged()
        saveTask?.cancel()
        saveTask = nil
        guard canSave else { return }
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            saveTask = nil
            persist()
        }
    }

    /// `false`, with `message` saying why, when there was no password
    /// to save or the Keychain refused it.
    @discardableResult
    private func persist() -> Bool {
        // An empty box means "unchanged", not "blank" — the password is never
        // pre-filled, so it is read back out of the Keychain and written
        // straight in again. It reaches no view state on the way through.
        let password = accountPassword.isEmpty ? (store.load()?.portalPass ?? "") : accountPassword
        guard !password.isEmpty else {
            // Only a saved account gets here with an empty box, so the
            // Keychain no longer gives its password back.
            message = "Couldn’t read the saved password. Enter it again."
            announce("Couldn’t read the saved password. Enter it again.")
            return false
        }
        let creds = Credentials(portalUser: loginCallsign, portalPass: password)
        do {
            try store.save(creds)
            // Rebuilding the station re-applies construction-time knobs — read
            // the persisted audio settings so devices + gains survive a
            // credential save (the codec policy is always prefer_slin16).
            let (station, hasCredentials) = CallSession.makeStation(
                credentials: creds, audio: UserDefaultsAudioSettingsStore().load())
            session.reconfigure(station: station, hasCredentials: hasCredentials)
            saved = true
            message = "Saved ✓"
            announce("Saved")
            return true
        } catch {
            message = "Couldn’t save to the Keychain."
            announce("Couldn’t save to the Keychain.")
            return false
        }
    }

    /// Try one sign-in without placing a call (astar-2fde). It waits on the
    /// network, so it runs off the main thread and comes back with the result,
    /// which `tests` drops if the callsign or password changed meanwhile.
    private func run(_ test: AllStarSignIn.ServiceTest) {
        // The account on screen is the one the operator means to test, so it
        // may have to be saved first. Decided before the waiting autosave is
        // cancelled: a refusal must not lose the edit.
        let step = SaveBeforeTest.signIn(
            typedPassword: accountPassword, callsign: loginCallsign, stored: store.load(),
            inCall: session.hasCallOrDial())
        if step == .finishCallFirst {
            guard let ticket = tests.begin(test.mode) else { return }
            let refusal = SettingsTestResult.finishCallFirst
            if tests.finish(ticket, refusal) { announce("\(test.name): \(refusal.text)") }
            return
        }
        saveTask?.cancel()
        saveTask = nil
        // When it can't be saved, `persist` has said so and there is no test.
        if step == .saveThenTest {
            guard persist() else { return }
        }
        guard let ticket = tests.begin(test.mode) else { return }
        message = nil
        let session = self.session
        DispatchQueue.global(qos: .userInitiated).async {
            let result = SettingsTestResult.signIn(
                Result { try session.testSignIn(test.mode) })
            DispatchQueue.main.async {
                if tests.finish(ticket, result) { announce("\(test.name): \(result.text)") }
            }
        }
    }

    private func clear() {
        try? store.clear()
        let (station, hasCredentials) = CallSession.makeStation(
            credentials: nil, audio: UserDefaultsAudioSettingsStore().load())
        session.reconfigure(station: station, hasCredentials: hasCredentials)
        // Not `operatorCallsign`: that is who you are, not an account detail,
        // and clearing an AllStarLink account must not take your M17 and
        // D-Star identity with it.
        accountPassword = ""
        saved = false
        tests.inputsChanged()
        message = "Cleared."
        announce("Cleared.")
    }

    /// Posts `text` as a VoiceOver announcement (astar-b167, audit F21): the
    /// save/test outcome messages above are view-local state that never
    /// reaches `CallSession`, so they go through the announcer's static
    /// one-off helper rather than a per-session planner. macOS-only (AppKit);
    /// a no-op on iOS until that platform gets its own announcer.
    private func announce(_ text: String) {
        #if os(macOS)
            AccessibilityAnnouncer.post(text, priority: .medium)
        #endif
    }
}

private struct SignInAdvancedOpenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// See `CredentialsView.advancedHeldOpen`.
    var signInAdvancedOpen: Bool {
        get { self[SignInAdvancedOpenKey.self] }
        set { self[SignInAdvancedOpenKey.self] = newValue }
    }
}

#Preview {
    CredentialsView()
        .environment(CallSession(station: NullStation()))
        .frame(width: 288)
        .padding()
}
