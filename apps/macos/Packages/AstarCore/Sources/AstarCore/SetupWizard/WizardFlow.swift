// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation

/// What happened on a step the last time the user left it forwards.
public enum WizardStepOutcome: Equatable, Sendable {
    /// Continue was pressed, and the step's save ran without an error.
    case saved
    /// Skip was pressed. Nothing was written.
    case skipped
}

/// What the main window should do when the call status changes while the
/// wizard might be open.
public enum WizardPaneChange: Equatable, Sendable {
    case stay
    /// A call or a dial started: close the wizard and show the dial card.
    case leaveForCall
}

/// Where the user is in the wizard, and how Continue, Skip, Back and the
/// Ready page's "go to this step" buttons move them.
///
/// The step list itself comes from `WizardPlan` and changes as networks are
/// ticked or a choice adds the dongle page, so the owner hands a new list to
/// `updateSteps(_:)` whenever its inputs change. Nothing here saves anything:
/// Continue runs the save it is given, and Skip runs none.
public struct WizardFlow: Equatable, Sendable {
    public private(set) var steps: [WizardStep]
    public private(set) var current: WizardStep
    /// What happened on each step this run. A step not in here was never
    /// left forwards (it was not reached, or the user went Back from it).
    public private(set) var outcomes: [WizardStep: WizardStepOutcome] = [:]
    /// True when the current step was opened from the Ready page, so
    /// Continue and Skip go back there instead of walking every later step.
    public private(set) var returnsToReady = false

    public init(steps: [WizardStep]) {
        self.steps = steps.isEmpty ? [.ready] : steps
        self.current = self.steps[0]
    }

    /// Where the current step sits in `steps`.
    public var index: Int { steps.firstIndex(of: current) ?? 0 }

    /// "Step N of M": every step before Ready is counted. `nil` on Ready.
    public var stepNumber: Int? { current == .ready ? nil : index + 1 }
    public var stepCount: Int { WizardPlan.stepCount(steps) }

    public var canGoBack: Bool { index > 0 }
    public var isOnReady: Bool { current == .ready }

    /// Run `save` for the current step, then move on. When `save` throws the
    /// user stays where they are, so they can fix the answer or skip.
    public mutating func continueStep(save: (WizardStep) throws -> Void) rethrows {
        try save(current)
        outcomes[current] = .saved
        next()
    }

    /// Move on without saving anything.
    public mutating func skip() {
        outcomes[current] = .skipped
        next()
    }

    /// The step after this one, or Ready when the step was opened from Ready.
    ///
    /// The Networks step is the exception to going straight back: a network
    /// ticked there has a page the user has not seen yet, so from Networks the
    /// pages that follow are walked in order.
    public mutating func next() {
        if current == .networks { returnsToReady = false }
        if returnsToReady {
            returnsToReady = false
            current = .ready
            return
        }
        let i = index
        current = i + 1 < steps.count ? steps[i + 1] : .ready
    }

    /// One step back. Does nothing on the first step.
    public mutating func back() {
        returnsToReady = false
        let i = index
        guard i > 0 else { return }
        current = steps[i - 1]
    }

    /// Jump to `step`, as the Ready page's buttons do. A step that is not in
    /// the list (a network that is no longer ticked) is ignored.
    public mutating func goTo(_ step: WizardStep) {
        guard steps.contains(step), step != current else { return }
        returnsToReady = current == .ready && step != .ready
        current = step
    }

    /// Take a new step list. The user stays on the step they are on; if that
    /// step went away, they land on whatever now sits in its place.
    public mutating func updateSteps(_ newSteps: [WizardStep]) {
        let newSteps = newSteps.isEmpty ? [WizardStep.ready] : newSteps
        guard newSteps != steps else { return }
        let oldIndex = index
        steps = newSteps
        if !steps.contains(current) {
            current = steps[min(oldIndex, steps.count - 1)]
        }
    }

    /// The network **Start using astar** selects: the selected one if it is
    /// ready, otherwise the first ticked network that is, in the order the
    /// wizard lists them. `nil` means none is ready, and the selection stays
    /// as it is. The dial field is never part of this.
    public static func networkAfterFinish(facts: NetworkFacts, ticked: Set<Network>) -> Network? {
        let ready = { (n: Network) in
            NetworkReadiness.isReady(n, facts: facts, ticked: ticked)
        }
        if let selected = facts.selectedNetwork, ready(selected) { return selected }
        return NetworkReadiness.offered(facts: facts).first(where: ready)
    }

    /// The ticks Finish remembers. Normally the ones Continue saved on the
    /// Networks step. When that step was skipped and nothing was ever saved,
    /// the networks already set up stand as the ticks, so a person whose
    /// account works keeps landing on the dial card rather than on Settings.
    public static func ticksToKeep(saved: Set<Network>, facts: NetworkFacts) -> Set<Network> {
        if !saved.isEmpty { return saved }
        return Set(
            NetworkReadiness.offered(facts: facts).filter {
                NetworkReadiness.isSetUp($0, facts: facts, ticked: [])
            })
    }

    /// A call starting while the wizard is open closes it to the dial card,
    /// so the call's meters and controls are what the user sees.
    public static func paneAfterStatusChange(wizardOpen: Bool, status: IaxStatus)
        -> WizardPaneChange
    {
        guard wizardOpen else { return .stay }
        switch status {
        case .dialing, .answered: return .leaveForCall
        case .idle, .hangup: return .stay
        }
    }
}

extension Network {
    /// The network's full name, as the wizard writes it.
    public var wizardName: String {
        switch self {
        case .allstar: return "AllStarLink"
        case .ysf: return "System Fusion"
        default: return displayName
        }
    }
}

extension WizardStep {
    /// The step's title, as the wizard's pages and the Ready list show it.
    public var title: String {
        switch self {
        case .callsign: return "Your callsign"
        case .sound: return "Sound"
        case .pushToTalk: return "Push-to-talk"
        case .networks: return "Networks"
        case .network(let n): return n.wizardName
        case .dongles: return "Dongles"
        case .ready: return "Ready"
        }
    }
}
