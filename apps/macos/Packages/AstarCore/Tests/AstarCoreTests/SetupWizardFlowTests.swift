// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

final class SetupWizardFlowTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "astar.tests.wizardflow.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func flow(ticked: Set<Network> = [.allstar], facts: NetworkFacts = wizardFacts())
        -> WizardFlow
    {
        WizardFlow(steps: WizardPlan.steps(ticked: ticked, facts: facts))
    }

    // MARK: - Moving between steps

    func testSkipSavesNothing() {
        var f = flow()
        XCTAssertEqual(f.current, .callsign)
        f.skip()
        XCTAssertEqual(f.current, .sound, "Skip still moves on")
        XCTAssertEqual(f.outcomes[.callsign], .skipped)
        XCTAssertNil(defaults.object(forKey: "m17.callsign"), "nothing was written")
        XCTAssertNil(defaults.object(forKey: WizardState.tickedKey))

        // Continue on the next step does run its save, which is the contrast.
        var saved: [WizardStep] = []
        f.continueStep { step in
            saved.append(step)
            defaults.set("x", forKey: "probe")
        }
        XCTAssertEqual(saved, [.sound])
        XCTAssertEqual(f.outcomes[.sound], .saved)
        XCTAssertEqual(f.current, .pushToTalk)
        XCTAssertEqual(defaults.string(forKey: "probe"), "x")
    }

    func testContinueStaysWhenTheSaveFails() {
        struct Refused: Error {}
        var f = flow()
        XCTAssertThrowsError(try f.continueStep { _ in throw Refused() })
        XCTAssertEqual(f.current, .callsign)
        XCTAssertNil(f.outcomes[.callsign])
    }

    func testBackReturnsToPreviousStep() {
        var f = flow()
        XCTAssertFalse(f.canGoBack, "the first step has nowhere to go back to")
        f.back()
        XCTAssertEqual(f.current, .callsign)
        f.skip()
        f.skip()
        XCTAssertEqual(f.current, .pushToTalk)
        XCTAssertTrue(f.canGoBack)
        f.back()
        XCTAssertEqual(f.current, .sound)
        f.back()
        XCTAssertEqual(f.current, .callsign)
    }

    func testStepNumbersCountEveryStepBeforeReady() {
        var f = flow()
        // callsign, sound, push-to-talk, networks, AllStarLink's page, ready.
        XCTAssertEqual(f.stepCount, 5)
        XCTAssertEqual(f.stepNumber, 1)
        f.goTo(.network(.allstar))
        XCTAssertEqual(f.stepNumber, 5)
        f.skip()
        XCTAssertEqual(f.current, .ready)
        XCTAssertNil(f.stepNumber, "Ready is not a numbered step")
    }

    func testTickingAddsNetworkPages() {
        var f = flow()
        f.goTo(.networks)
        XCTAssertEqual(f.stepCount, 5)
        // D-Star with no dongle starts on Software; DMR always needs a dongle.
        f.updateSteps(WizardPlan.steps(ticked: [.allstar, .dstar, .dmr], facts: wizardFacts()))
        XCTAssertEqual(f.current, .networks, "ticking never moves the user")
        XCTAssertEqual(
            f.steps,
            [
                .callsign, .sound, .pushToTalk, .networks, .network(.allstar),
                .network(.dstar), .network(.dmr), .dongles, .ready,
            ])
        XCTAssertEqual(f.stepCount, 8)
        f.skip()
        XCTAssertEqual(f.current, .network(.allstar))
    }

    func testChoosingTheDongleForDStarAddsTheDonglePage() {
        let ticked: Set<Network> = [.dstar]
        var f = flow(ticked: ticked)
        f.goTo(.network(.dstar))
        XCTAssertFalse(f.steps.contains(.dongles))
        f.updateSteps(
            WizardPlan.steps(ticked: ticked, facts: wizardFacts(dstarChoiceSaved: .dongle)))
        XCTAssertEqual(f.current, .network(.dstar))
        f.skip()
        XCTAssertEqual(f.current, .dongles)
    }

    func testAStepThatGoesAwayLandsOnItsNeighbour() {
        var f = flow(ticked: [.allstar, .dmr])
        f.goTo(.dongles)
        f.updateSteps(WizardPlan.steps(ticked: [.allstar], facts: wizardFacts()))
        XCTAssertEqual(f.current, .ready)
    }

    func testAStepOpenedFromReadyReturnsToReady() {
        var f = flow()
        f.goTo(.ready)
        f.goTo(.sound)
        f.continueStep { _ in }
        XCTAssertEqual(f.current, .ready)
        f.goTo(.callsign)
        f.skip()
        XCTAssertEqual(f.current, .ready)
    }

    func testNetworksOpenedFromReadyWalksTheNewPages() {
        var f = flow()
        f.goTo(.ready)
        f.goTo(.networks)
        f.updateSteps(WizardPlan.steps(ticked: [.allstar, .nxdn], facts: wizardFacts()))
        f.continueStep { _ in }
        XCTAssertEqual(f.current, .network(.allstar), "new pages are walked, not jumped over")
    }

    // MARK: - Finishing

    func testFinishSelectsFirstReadyNetwork() {
        // The selected network (NXDN) has no dongle plugged in, so it is not
        // ready. EchoLink and M17 both are, and EchoLink comes first in the
        // order the wizard lists networks.
        let facts = wizardFacts(
            echolinkCallsign: "N0CALL", echolinkSavedCallsigns: ["N0CALL"], nxdnID: "1",
            trustedDongles: [wizardDongle], selectedNetwork: .nxdn)
        XCTAssertEqual(
            WizardFlow.networkAfterFinish(facts: facts, ticked: [.nxdn, .echolink, .m17]),
            .echolink)
        XCTAssertEqual(
            WizardFlow.networkAfterFinish(facts: facts, ticked: [.nxdn, .m17]), .m17)
    }

    func testFinishKeepsReadySelectedNetwork() {
        let facts = wizardFacts(hasPortalPassword: true, selectedNetwork: .echolink)
        let ready = wizardFacts(
            hasPortalPassword: true, echolinkCallsign: "N0CALL",
            echolinkSavedCallsigns: ["N0CALL"], selectedNetwork: .echolink)
        XCTAssertEqual(
            WizardFlow.networkAfterFinish(facts: ready, ticked: [.allstar, .echolink]),
            .echolink)
        // When nothing is ready the selection stays as it is.
        XCTAssertNil(WizardFlow.networkAfterFinish(facts: facts, ticked: []))
    }

    // MARK: - Leaving

    func testCallStartLeavesWizard() {
        XCTAssertEqual(
            WizardFlow.paneAfterStatusChange(wizardOpen: true, status: .dialing), .leaveForCall)
        XCTAssertEqual(
            WizardFlow.paneAfterStatusChange(wizardOpen: true, status: .answered), .leaveForCall)
        XCTAssertEqual(
            WizardFlow.paneAfterStatusChange(wizardOpen: true, status: .hangup), .stay)
        XCTAssertEqual(WizardFlow.paneAfterStatusChange(wizardOpen: true, status: .idle), .stay)
        XCTAssertEqual(
            WizardFlow.paneAfterStatusChange(wizardOpen: false, status: .answered), .stay)
    }

    // MARK: - Where the window opens

    func testFirstLaunchOpensWizard() {
        XCTAssertEqual(
            FirstRunPresentation.launchWindow(
                hasCredentials: false, hasShownWelcome: false, wizardFinished: false),
            .setupWizard)
        XCTAssertEqual(
            FirstRunPresentation.launchWindow(
                hasCredentials: true, hasShownWelcome: false, wizardFinished: false),
            .none, "someone with an account is not stopped")
        XCTAssertEqual(
            FirstRunPresentation.launchWindow(
                hasCredentials: false, hasShownWelcome: false, wizardFinished: true),
            .none)
    }

    func testUpgraderNotInterrupted() {
        // Saw the old first-run Settings page once, still has no account, and
        // never ran the wizard: nothing pops up at launch, and the window opens
        // where it always has, on Settings.
        XCTAssertEqual(
            FirstRunPresentation.launchWindow(
                hasCredentials: false, hasShownWelcome: true, wizardFinished: false),
            .none)
        XCTAssertEqual(
            WindowLanding.decide(state: WizardState(), facts: wizardFacts(), hasCredentials: false),
            .settings)
    }

    // MARK: - Facts and links

    @MainActor
    func testFactsAreReadFromWhatIsSaved() throws {
        let dmr = InMemoryDmrPasswordStore()
        try dmr.save("pw", system: "brandmeister")
        let fake = FakeStation()
        fake.compiledNetworks = [.m17, .dstar]
        let session = CallSession(
            station: fake, hasCredentials: true, audioStore: MemoryAudioStore(),
            dmrPasswords: dmr, userDefaults: defaults)
        session.operatorCallsign = " N0CALL "
        session.nxdnRadioID = "1234"
        DStarVocoderPreference.save(.software, defaults)
        let enroller = FakeVocoderEnroller()
        enroller.candidatesToReturn = [VocoderCandidate(serial: "T1", port: "/dev/null")]
        let trust = InMemoryVocoderTrustStore()
        trust.stored = [
            wizardDongle, TrustedVocoder(serial: "T2", prodid: nil, model: nil, lastSeen: nil),
        ]
        let vocoders = VocoderSettings(store: trust, enroller: enroller, dstarDefaults: defaults)
        vocoders.refresh()

        let facts = NetworkFacts.current(
            session: session, vocoders: vocoders, selectedNetwork: .nxdn, defaults: defaults)
        XCTAssertEqual(facts.compiled, [.m17, .dstar])
        XCTAssertTrue(facts.hasPortalPassword)
        XCTAssertEqual(facts.dmrSystemsWithPassword, ["brandmeister"])
        XCTAssertEqual(facts.nxdnID, session.nxdnRadioID)
        XCTAssertEqual(facts.dstarChoiceSaved, .software)
        XCTAssertEqual(facts.connectedDongleSerials, ["T1"], "only trusted sticks plugged in")
        XCTAssertEqual(facts.callsign, "N0CALL")
        XCTAssertEqual(facts.selectedNetwork, .nxdn)
    }

    func testFirstContactLinkIsOnTheDocsSite() {
        XCTAssertEqual(
            AboutLinks.firstContactGuide.absoluteString,
            "https://rcludwick.github.io/astar/macos/first-run/#5-make-a-contact")
        XCTAssertEqual(AboutLinks.firstContactGuide.fragment, "5-make-a-contact")
    }

    func testFinishWithNetworksSkippedKeepsAnExistingAccountOnTheDialCard() {
        let facts = wizardFacts(hasPortalPassword: true, selectedNetwork: .allstar)
        let ticks = WizardFlow.ticksToKeep(saved: [], facts: facts)
        XCTAssertEqual(ticks, [.allstar])
        XCTAssertEqual(WizardFlow.networkAfterFinish(facts: facts, ticked: ticks), .allstar)
        let state = WizardState(finished: true, ticked: ticks)
        XCTAssertEqual(
            WindowLanding.decide(state: state, facts: facts, hasCredentials: true), .dial(.allstar))
    }

    func testFinishKeepsTheTicksContinueSavedAndInventsNoneForANewUser() {
        let facts = wizardFacts(hasPortalPassword: true)
        XCTAssertEqual(WizardFlow.ticksToKeep(saved: [.m17], facts: facts), [.m17])
        XCTAssertEqual(WizardFlow.ticksToKeep(saved: [], facts: wizardFacts()), [])
    }

    func testAHiddenWindowIsNotSettingsOpen() {
        XCTAssertTrue(SetupPaneButtonRule.setupPaneOpen(paneIsSetupPane: true, windowVisible: true))
        XCTAssertFalse(SetupPaneButtonRule.setupPaneOpen(paneIsSetupPane: true, windowVisible: false))
        XCTAssertFalse(SetupPaneButtonRule.setupPaneOpen(paneIsSetupPane: false, windowVisible: true))
    }
}
