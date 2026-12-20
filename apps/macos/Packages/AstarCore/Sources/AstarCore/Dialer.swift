// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import Observation

/// The dial field and the routing behind Connect: what the next dial names,
/// which network it goes out on, and the line that says why the last one
/// failed.
///
/// It lives here rather than in the popover so a dial can be started while
/// the window is closed (a Bluetooth button, say) and still take exactly the
/// path the Connect button takes. The popover binds its field, its network
/// picker and its error line to one shared instance.
@MainActor
@Observable
public final class Dialer {
    /// The preferences key the network choice has always been saved under,
    /// so a choice made before the dialer existed carries over.
    public static let networkKey = "ui.network"

    private let session: CallSession
    private let defaults: UserDefaults
    /// The `UserDefaults.didChangeNotification` observer. Written once, in
    /// `init`, and read again only in `deinit`.
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: NSObjectProtocol?

    /// What the next dial names: a node number, an address, a reflector and
    /// module, a station. Not persisted; every launch starts with it empty.
    public var target: String = ""

    /// Why the last dial or hang-up failed, shown under the dial card. Reset
    /// at the start of every attempt.
    public private(set) var errorText: String?

    /// The network the next dial goes out on (astar-9b3e), as its raw value.
    /// Remembered across launches under `networkKey`; resolves through
    /// `Network.resolve` (see `selectedNetwork`) so a stale or unavailable
    /// raw value falls back to `.allstar`. An absent key reads as AllStar and
    /// is not written until something is chosen.
    public var networkRaw: String {
        didSet {
            if defaults.string(forKey: Self.networkKey) != networkRaw {
                defaults.set(networkRaw, forKey: Self.networkKey)
            }
        }
    }

    /// Told as a dial starts, whoever started it, before `connect` returns.
    /// A plain call rather than a `watch` on `isConnecting`: that reports a
    /// turn later, when the caller may already have claimed the dial.
    @ObservationIgnored public var onDialStarted: (() -> Void)?

    /// Told when a dial fails, with the text that was dialled and the
    /// message now in `errorText`.
    @ObservationIgnored public var onDialFailed: ((_ node: String, _ message: String) -> Void)?

    /// The talkgroups last dialed on DMR network `system`, newest first.
    public func usedDmrTalkgroups(system: String) -> [UInt32] {
        DmrUsedTalkgroups(defaults: defaults).used(system: system)
    }

    public init(session: CallSession, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
        self.networkRaw = defaults.string(forKey: Self.networkKey) ?? Network.allstar.rawValue
        // A config import writes the key behind our back; follow it, the way
        // `@AppStorage` did when the popover held this value.
        // The read waits for the next main-actor turn, so it never runs
        // inside the write (`networkRaw`'s own `didSet` is one).
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.followStoredNetwork() }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    private func followStoredNetwork() {
        let stored = defaults.string(forKey: Self.networkKey) ?? Network.allstar.rawValue
        if stored != networkRaw { networkRaw = stored }
    }

    /// The networks the engine can drive right now. `dstar` is a fact
    /// about the desk rather than the build — the segment appears when a
    /// ThumbDV is attached, because D-Star voice is AMBE and astar has no
    /// software vocoder to offer without one.
    public var availableNetworks: [Network] {
        Network.available(
            m17: session.m17Available, dstar: session.dstarAvailable,
            ysf: session.ysfAvailable, nxdn: session.nxdnAvailable,
            dmr: session.dmrAvailable, p25: session.p25Available,
            echolink: session.echolinkAvailable)
    }

    public var selectedNetwork: Network {
        Network.resolve(
            networkRaw, m17: session.m17Available, dstar: session.dstarAvailable,
            ysf: session.ysfAvailable, nxdn: session.nxdnAvailable,
            dmr: session.dmrAvailable, p25: session.p25Available,
            echolink: session.echolinkAvailable)
    }

    /// The target with surrounding whitespace trimmed: what is dialled,
    /// starred and saved.
    public var trimmedTarget: String { target.trimmingCharacters(in: .whitespaces) }

    /// Whether a saved entry's network is offered right now.
    public func isAvailable(_ entry: NodeEntry) -> Bool {
        availableNetworks.contains(entry.network)
    }

    /// Fill the dial from a saved entry. The network first, then the text:
    /// `networkRaw` directly, not the picker's clearing binding, so the
    /// switch does not clear the field it is about to fill.
    public func select(_ entry: NodeEntry) {
        networkRaw = entry.network.rawValue
        target = entry.node
    }

    /// Put a message in the error line — a failure the session reports
    /// after the dial itself returned (astar-9f48).
    public func showError(_ message: String) {
        errorText = message
    }

    public func clearError() {
        errorText = nil
    }

    /// Dial whatever the field holds on the selected network. A no-op while
    /// a dial is already in flight, and for text that names nothing.
    /// `beforeReflectorDial` runs on reflector networks only, right before
    /// the dial goes out (the popover commits its callsign prompt there).
    public func connect(beforeReflectorDial: (() -> Void)? = nil) {
        guard !session.isConnecting else { return }
        // The selected network is read here (main thread), once, rather
        // than inside the background closures below.
        let network = selectedNetwork
        switch network {
        case .allstar, .hamlink:
            // Smart dial routing (astar-427f): digits dial as a node through
            // the registrar; a host/host:port dials that address directly,
            // and node@host[:port] dials that node at that address. The
            // typed text doubles as the display/recents label. The WT
            // dial's CALLING_NUMBER is the destination node selector, so
            // a bare address sends the address itself there; only the
            // node@ form names a node the far end can `Rpt()` into
            // (`CallSession.connectAllStar` splits it). Unparseable text
            // is unreachable via the button (disabled) but can arrive via
            // onSubmit — refuse it the same way as empty input.
            guard let parsed = DialTarget.parse(target) else { return }
            switch parsed {
            case .node(let value):
                dispatchConnect(node: value, network: network, address: nil)
            case .address(let value):
                dispatchConnect(node: value, network: network, address: value)
            case .nodeAtAddress(_, let address):
                dispatchConnect(node: trimmedTarget, network: network, address: address)
            }
        case .m17, .dstar, .ysf, .nxdn, .dmr, .p25:
            // Every reflector network resolves its target engine-side
            // (`CallSession.connect(node:network:)` → `m17Target` /
            // `dstarTarget` / `ysfTarget` / `nxdnTarget` / `dmrTarget` /
            // `p25Target`,
            // directory first and address second) — this is
            // only the same "unreachable via the disabled button, but
            // refuse it on Enter too" guard as above.
            guard session.canDial(target, network: network) else { return }
            // Pick up whatever's in the callsign prompt (if it's still
            // showing) before dialing, so a dial started without leaving
            // that field still uses what was typed (astar-c2e5 Task 9).
            beforeReflectorDial?()
            dispatchConnect(node: trimmedTarget, network: network, address: nil)
        case .echolink:
            // A station from the directory's list, by node number or
            // callsign; `CallSession.echolinkTarget` is the question both
            // the button and this guard ask. EchoLink dials with its own
            // login callsign, so there is no callsign prompt to commit.
            guard session.canDial(target, network: network) else { return }
            dispatchConnect(node: trimmedTarget, network: network, address: nil)
        }
    }

    /// Common tail of `connect()`: dial `n` on `network` (or `address`
    /// directly, the AllStar manual-address escape hatch) off the main
    /// thread, then hop back to publish the result. `session.connect`
    /// blocks (the WT path mints a portal token over HTTP, ~400ms) — run it
    /// off the main thread so the popover stays responsive. `isConnecting`
    /// drives the spinner and disables the button against double-taps.
    private func dispatchConnect(node n: String, network: Network, address: String?) {
        errorText = nil
        // The popover always called `session.connect` off the main thread;
        // CallSession's connect is a blocking worker built for exactly that.
        nonisolated(unsafe) let session = self.session
        session.setConnecting(true)
        onDialStarted?()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                // records dialedNode on the session
                if let address {
                    try session.connect(node: n, address: address)
                } else {
                    try session.connect(node: n, network: network)
                }
                DispatchQueue.main.async {
                    self.errorText = nil
                    session.setConnecting(false)
                }
            } catch {
                NSLog("[astar] connect FAILED node=%@: %@", n, String(describing: error))
                // `dialedNode` is NOT cleared here (astar-dialrace): a
                // stale dial's own failure would otherwise clobber a
                // NEWER dial's already-published intent the same way the
                // original wedge did, just at this one field. `session
                // .connect` now drops `dialedNode` itself, generation-
                // gated, on a genuinely-current failed dial — see
                // `CallSession.connectAllStar`/`connectM17`.
                DispatchQueue.main.async {
                    // Mapped, not localizedDescription: StationError isn't
                    // LocalizedError, so the default text is useless (astar-0217).
                    let message = connectFailureMessage(for: error, node: n)
                    self.errorText = message
                    session.setConnecting(false)
                    self.onDialFailed?(n, message)
                }
            }
        }
    }

    public func disconnect() {
        do {
            try session.disconnect()  // clears dialedNode on the session
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}
