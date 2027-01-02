// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Which renderer draws a state. The Mac's draws every `.mac` state in its
/// own `size`; the iPhone's draws every `.phone` state in `phoneSize`.
public enum ShotPlatform: Hashable {
    case mac
    case phone
}

/// One picture: a name, light or dark, a size in points, what to do to a
/// fresh `ShotEnvironment` first, and the view to draw.
public struct ShotState {
    public let name: String
    public let scheme: ColorScheme
    public let size: CGSize
    public let setup: @MainActor (ShotEnvironment) -> Void
    public let view: @MainActor (ShotEnvironment) -> AnyView
    /// Who draws it. Both, unless the screen is one a phone does not have
    /// (serial, Send Picture) or the state is only a phone's.
    public var platforms: Set<ShotPlatform> = [.mac, .phone]
    /// A page of astar's controls beside the stock ones rather than a screen
    /// of the app, so a page of screens can leave it out.
    public var isGallery = false
    /// Set for a state drawn at a size of its own on the iPhone.
    var phoneSizeOverride: CGSize?
    /// The size in points the iPhone's picture is drawn at: an iPhone 17's
    /// width, and its height or the Mac picture's, whichever is taller, so a
    /// tall state (every Settings section) shows the part it is about. A
    /// landscape state names its own size.
    public var phoneSize: CGSize {
        phoneSizeOverride
            ?? CGSize(
                width: ShotCatalog.phoneSize.width,
                height: max(ShotCatalog.phoneSize.height, size.height))
    }

    /// This state drawn on a phone as tall as the content needs, not one
    /// screen: the main panel scrolls, and what a picture or change check is
    /// about may sit below the first screenful.
    var tallOnPhone: ShotState {
        var copy = self
        copy.phoneSizeOverride = CGSize(
            width: ShotCatalog.phoneSize.width, height: ShotCatalog.phoneTallHeight)
        return copy
    }

    /// This state, tall enough on an iPhone for Settings → Spectrum: it is
    /// near the end of the list, and `phoneTallHeight` cuts off its last row.
    var tallEnoughForSpectrum: ShotState {
        var copy = self
        copy.phoneSizeOverride = CGSize(width: ShotCatalog.phoneSize.width, height: 2050)
        return copy
    }

    /// This state, drawn by `platforms` only.
    func only(_ platforms: Set<ShotPlatform>) -> ShotState {
        var copy = self
        copy.platforms = platforms
        return copy
    }
}

/// One proof that a screen still follows its model: draw `before`, run
/// `mutate` on the same live view, let the run loop turn, draw again. The
/// new picture must differ from `before` AND match a fresh drawing of
/// `target`, the state the mutation should have reached. A view that
/// draws its first frame correctly but stopped observing the model fails
/// here and nowhere else, even when something else on screen did move.
public struct ShotChangeCheck {
    public let name: String
    public let before: ShotState
    public let mutate: @MainActor (ShotEnvironment) -> Void
    public let target: ShotState
    /// Where the check can run at all, apart from where its states are drawn.
    var only: Set<ShotPlatform> = [.mac, .phone]

    /// A check runs where both of its states are drawn.
    public var platforms: Set<ShotPlatform> {
        before.platforms.intersection(target.platforms).intersection(only)
    }
}

/// Every state the picture check draws, and the fixed data behind them.
public enum ShotCatalog {
    // MARK: - Fixed data

    static let callsign = "N0CALL"
    static let node = "516228"
    static let nodeLabel = "AR Newswire"

    /// Window sizes in points. Widths are the panes' ideal widths in
    /// `MainPanel`; heights are tall enough to show every row the state
    /// opens.
    static let mainSize = CGSize(width: 470, height: 760)
    /// The Mac window at its narrowest.
    static let narrowSize = CGSize(width: 310, height: 760)
    static let settingsSize = CGSize(width: 390, height: 1400)
    static let analyzerSize = CGSize(width: 480, height: 720)
    /// An iPhone 17 upright and on its side, in points.
    public static let phoneSize = CGSize(width: 393, height: 852)
    static let phoneTallHeight: CGFloat = 1400
    static let phoneLandscapeSize = CGSize(width: 852, height: 393)

    /// What a fresh suite holds before anything is built: the operator's
    /// callsign, and the fixed node saved as a favorite so a call to it
    /// shows its name.
    static func seed(_ defaults: UserDefaults) {
        defaults.set(callsign, forKey: "m17.callsign")
        UserDefaultsNodeDirectoryStore(defaults).upsert(
            NodeEntry(
                id: "shots-favorite", label: nodeLabel, node: node, favorite: true,
                lastUsed: ShotEnvironment.frozenNow))
    }

    /// The level graph's fixed history: 120 samples, a slow receive swell
    /// with one transmit burst in the middle, the same every run.
    static let levelHistory: LevelHistory = {
        var history = LevelHistory(capacity: 40)
        for i in 0..<120 {
            let t = Double(i)
            let rx = -60 + 42 * (0.5 + 0.5 * sin(t * 0.23)) * (i % 7 == 0 ? 0.6 : 1)
            let tx: Double = (95..<112).contains(i) ? -24 + 6 * sin(t * 0.9) : -60
            history.append(tx: Float(tx), rx: Float(rx))
        }
        return history
    }()

    static let reflectorFeed = """
        {"api_version": "v1", "attribution": "Fixed reflector data for the picture check.",
         "client_refresh_days": 7, "count": 2, "generated": "2026-01-01",
         "reflectors": [
          {"id": "M17-002", "name": "Picture Check M17", "network": "m17", "country": "GB",
           "source": "dvref",
           "dial": {"kind": "m17", "callsign": "M17-002", "host": "m17.invalid",
                    "port": 17000, "modules": ["A", "B"]}},
          {"id": "XLX000", "name": "XLX000", "network": "dstar", "country": "BR",
           "source": "xlx", "aliases": ["XRF000"],
           "dial": {"kind": "dextra", "callsign": "XRF000", "host": "xlx.invalid",
                    "port": 30001}}
         ]}
        """

    static let allstarFeed = """
        {"api_version": "v1", "attribution": "Fixed AllStar data for the picture check.",
         "client_refresh_days": 7, "count": 2, "generated": "2026-01-01",
         "nodes": [
          {"node": "516228", "callsign": "N0CALL", "description": "AR Newswire",
           "location": "Picture check"},
          {"node": "2000", "callsign": "N0CALL", "description": "Public hub",
           "location": "Picture check"}
         ]}
        """

    /// What the directory change checks sync to: nothing at all, then
    /// three rows.
    static let emptyReflectorFeed = """
        {"api_version": "v1", "attribution": "Fixed reflector data for the picture check.",
         "client_refresh_days": 7, "count": 0, "generated": "2026-01-01", "reflectors": []}
        """

    static let threeReflectorFeed = """
        {"api_version": "v1", "attribution": "Fixed reflector data for the picture check.",
         "client_refresh_days": 7, "count": 3, "generated": "2026-01-01",
         "reflectors": [
          {"id": "M17-002", "name": "Picture Check M17", "network": "m17", "country": "GB",
           "source": "dvref",
           "dial": {"kind": "m17", "callsign": "M17-002", "host": "m17.invalid",
                    "port": 17000, "modules": ["A", "B"]}},
          {"id": "M17-003", "name": "Second Picture M17", "network": "m17", "country": "DE",
           "source": "dvref",
           "dial": {"kind": "m17", "callsign": "M17-003", "host": "m17b.invalid",
                    "port": 17000, "modules": ["C"]}},
          {"id": "XLX000", "name": "XLX000", "network": "dstar", "country": "BR",
           "source": "xlx", "aliases": ["XRF000"],
           "dial": {"kind": "dextra", "callsign": "XRF000", "host": "xlx.invalid",
                    "port": 30001}}
         ]}
        """

    /// `threeReflectorFeed` and a P25 reflector.
    static let fourReflectorFeed =
        threeReflectorFeed
        .replacingOccurrences(of: "\"count\": 3", with: "\"count\": 4")
        .replacingOccurrences(
            of: "\"reflectors\": [",
            with: """
                "reflectors": [
                  {"id": "10200", "name": "Picture Check P25", "network": "p25",
                   "country": "GB", "source": "dvref",
                   "dial": {"kind": "p25", "host": "p25.invalid", "port": 41000}},
                """)

    static let emptyAllStarFeed = """
        {"api_version": "v1", "attribution": "Fixed AllStar data for the picture check.",
         "client_refresh_days": 7, "count": 0, "generated": "2026-01-01", "nodes": []}
        """

    static let threeAllStarFeed = """
        {"api_version": "v1", "attribution": "Fixed AllStar data for the picture check.",
         "client_refresh_days": 7, "count": 3, "generated": "2026-01-01",
         "nodes": [
          {"node": "516228", "callsign": "N0CALL", "description": "AR Newswire",
           "location": "Picture check"},
          {"node": "2000", "callsign": "N0CALL", "description": "Public hub",
           "location": "Picture check"},
          {"node": "2001", "callsign": "N0CALL", "description": "Second hub",
           "location": "Picture check"}
         ]}
        """

    /// The B02PTT unit the Bluetooth change check links. Never a real
    /// device: the central is the no-op one, and every link event is fed
    /// by hand.
    static let bluetoothUnit = UUID(uuidString: "5A0C0000-0000-4000-8000-000000000001")!
    static let bluetoothName = "B02PTT-0000"
    static let bluetoothDeviceID = "inrico-b02ptt"
    static let m600Name = "PTT-M600"

    /// The saved config the setup change check switches to: a headset,
    /// so applying it opens no serial device.
    static let headsetSetup = Setup(
        id: "shots-headset", name: "Desk headset",
        hardwareProfileID: HardwareProfileRegistry.headsetID)

    /// The capture device the device-list check selects, then sees a
    /// second copy of plugged in.
    static let clashingInput = ShotStation.inputs[1]

    static let serialSize = CGSize(width: 420, height: 520)
    static let signInTestedSize = CGSize(width: 390, height: 420)
    static let dmrTestedSize = CGSize(width: 390, height: 340)

    /// Made up: no such registration, and the password is never drawn.
    static let dmrRadioID = "1234567"
    static let madeUpPassword = "picture-check"

    // MARK: - Driving the session

    /// Dial the fixed node and let the station answer with `snapshot`.
    @MainActor
    static func call(_ env: ShotEnvironment, _ snapshot: CallSnapshot = ShotStation.answered) {
        try? env.session.connect(node: node, network: .allstar)
        env.station.snapshot = snapshot
        env.session.poll()
    }

    @MainActor
    static func receiving(_ env: ShotEnvironment) {
        var snap = ShotStation.answered
        snap.rxDB = ShotStation.rxDB86
        snap.remotePTT = true
        call(env, snap)
    }

    /// A P25 talkgroup, linked, with a talker on the air. P25 is
    /// receive only and software, so this needs no stick; the reflector
    /// is a `.invalid` host and the dial reaches only `ShotStation`.
    @MainActor
    static func p25Receiving(_ env: ShotEnvironment, talker: String = p25Talker) {
        var available = ShotStation.idle
        available.p25Available = true
        env.station.snapshot = available
        env.session.poll()
        env.session.reflectorIndex = ReflectorIndex(entries: [
            DirectoryEntry(
                network: .p25, id: "10200", name: "P25 10200",
                dial: .p25(host: "p25.invalid", port: 41000))
        ])
        try? env.session.connect(node: "10200", network: .p25)
        var snap = ShotStation.answered
        snap.p25Available = true
        snap.p25Active = true
        snap.rxDB = ShotStation.rxDB86
        snap.remotePTT = true
        env.station.p25 = p25State(talker: talker)
        env.station.snapshot = snap
        env.session.poll()
    }

    /// An M17 call with a talker on the air and three stations heard. The dial
    /// reaches only `ShotStation`.
    @MainActor
    static func m17Receiving(_ env: ShotEnvironment) {
        try? env.session.connect(node: "M17-002 A", network: .m17)
        var snap = ShotStation.answered
        snap.negotiatedFormat = nil
        snap.m17Active = true
        snap.rxDB = ShotStation.rxDB86
        snap.remotePTT = true
        env.station.m17 = M17State(link: .linked, receiving: true, talker: callsign)
        env.station.heardList = heardList(network: "m17")
        env.station.snapshot = snap
        env.session.poll()
    }

    static func heardList(network: String) -> [HeardEntry] {
        [
            HeardEntry(callsign: callsign, network: network, ageMs: 4_000),
            HeardEntry(callsign: "\(callsign) B", network: network, ageMs: 95_000),
            HeardEntry(callsign: "\(callsign) C", network: network, ageMs: 3_700_000),
        ]
    }

    /// The talker the P25 picture shows, and the one the talker change
    /// check starts from.
    static let p25Talker = "3112345"
    static let p25EarlierTalker = "3119876"

    static func p25State(talker: String, vocoderNotice: String? = nil) -> P25State {
        P25State(
            link: .linked, reflector: "p25.invalid:41000", lastHeard: talker,
            lastHeardID: UInt32(talker), talkgroup: 10200, framesRx: 90, receiving: true,
            vocoderNotice: vocoderNotice)
    }

    /// What the vocoder notice check has the live P25 link report.
    static let p25VocoderNotice =
        "The chosen P25 vocoder could not be used, so this link uses OP25 IMBE."

    /// Settings → Vocoders as a build with the vocals vocoder shows it.
    @MainActor
    static func vocalsVocoders(_ env: ShotEnvironment) {
        env.pretendVocalsBuild()
        openSettings(env, expanded: .vocoders)
    }

    @MainActor
    static func openSettings(_ env: ShotEnvironment, expanded: SettingsSectionID?) {
        for id in SettingsSectionID.allCases {
            env.settingsDisclosure.setExpanded(id, id == expanded)
        }
        env.navigation.pane = .settings
    }

    /// Settings → RadioID database with the switch `on` and a database of
    /// 312,456 DMR and 7,890 NXDN operators synced two days ago.
    /// `failure`, when given, is what the last sync reported.
    @MainActor
    static func radioIDSettings(
        _ env: ShotEnvironment, on: Bool, failure: String? = nil
    ) {
        openSettings(env, expanded: .radioid)
        guard on else { return }
        env.radioIDStore.held = RadioIDStats(
            dmr: 312_456, nxdn: 7_890, syncedAt: Date().addingTimeInterval(-2 * 86_400))
        env.radioIDStore.failure = failure
        let radioID = env.radioID
        env.track {
            await radioID.setSyncEnabled(true)
            await radioID.refreshStats()
        }
    }

    /// Sync the reflector directory to `feed`, from memory. The sync
    /// lands on the main actor, and the picture waits for it.
    @MainActor
    static func syncReflectors(_ env: ShotEnvironment, _ feed: String) {
        env.reflectorFetcher.payload = Data(feed.utf8)
        let directory = env.reflectors
        env.track { _ = try? await directory.sync(trigger: .manual) }
    }

    /// Sync the AllStar node directory to `feed`, from memory.
    @MainActor
    static func syncAllStar(_ env: ShotEnvironment, _ feed: String) {
        env.allstarFetcher.payload = Data(feed.utf8)
        let directory = env.allstar
        env.track { _ = try? await directory.sync(trigger: .manual) }
    }

    /// Attach the Bluetooth button with one unit confirmed, adapter on,
    /// searching. Builds only the no-op central; nothing is opened.
    @MainActor
    static func bluetoothSearching(
        _ env: ShotEnvironment, deviceID: String = bluetoothDeviceID, name: String = bluetoothName
    ) {
        UserDefaultsBluetoothPTTLocalStore(env.defaults).confirm(
            BLEConfirmation(
                platformID: bluetoothUnit, advertisedName: name,
                confirmedAt: ShotEnvironment.frozenNow),
            deviceID: deviceID)
        env.bluetooth.attach(session: env.session, spec: BluetoothPTTSpec(deviceID: deviceID))
        env.bluetooth.centralAdapterChanged(.on)
    }

    /// The searching unit is found, linked and subscribed, fed by hand
    /// through the controller's own delegate methods.
    @MainActor
    static func bluetoothConnect(_ env: ShotEnvironment, name: String = bluetoothName) {
        guard let device = env.bluetooth.device else { return }
        let bt = env.bluetooth
        bt.centralDiscovered(
            BLEPeripheralRef(identifier: bluetoothUnit, name: name), rssi: -55)
        bt.centralConnected(bluetoothUnit, epoch: 1)
        bt.centralDiscoveredGATT(
            bluetoothUnit, epoch: 1,
            characteristics: [
                BLEGattCharacteristic(
                    service: device.serviceUUID, uuid: device.characteristicUUID,
                    properties: 0x10)
            ])
        bt.centralSubscribed(bluetoothUnit, epoch: 1)
    }

    /// Save the headset config and open Settings on the saved configs.
    @MainActor
    static func savedHeadset(_ env: ShotEnvironment) {
        env.setups.update(headsetSetup)
        openSettings(env, expanded: .savedConfigs)
    }

    /// Save the headset config naming `input`, and apply it.
    @MainActor
    static func applyHeadset(_ env: ShotEnvironment, input: String) {
        var setup = headsetSetup
        setup.inputDevice = input
        env.setups.update(setup)
        env.setups.apply(id: setup.id)
    }

    /// The headset config naming `input`, applied, with Quick settings
    /// open on the call card.
    @MainActor
    static func quickSettingsOnHeadset(_ env: ShotEnvironment, input: String) {
        applyHeadset(env, input: input)
        env.defaults.set(true, forKey: "ui.quickSettingsExpanded")
    }

    // MARK: - States

    static func popover(_ env: ShotEnvironment) -> AnyView {
        AnyView(MainPanel(settingsDisclosure: env.settingsDisclosure))
    }

    /// One state in both schemes, `-light` and `-dark`.
    static func both(
        _ name: String, size: CGSize = mainSize,
        _ setup: @escaping @MainActor (ShotEnvironment) -> Void = { _ in }
    ) -> [ShotState] {
        [(ColorScheme.light, "light"), (.dark, "dark")].map { scheme, suffix in
            ShotState(
                name: "\(name)-\(suffix)", scheme: scheme, size: size, setup: setup,
                view: { popover($0) })
        }
    }

    static var mainPanel: [ShotState] {
        both("idle")
            + both("connecting") { env in
                var snap = ShotStation.idle
                snap.status = .dialing
                call(env, snap)
            }
            + both("connected") { call($0) }
            + both("receiving") { receiving($0) }
            + both("transmitting") { env in
                var snap = ShotStation.answered
                snap.ptt = true
                snap.pttSources = [.manual]
                snap.txDB = ShotStation.txDB60
                snap.inputDB = ShotStation.txDB60
                call(env, snap)
            }
            + both("forced-stop") { env in
                var snap = ShotStation.answered
                snap.pttForcedSeq = 1
                snap.pttForcedSources = [.manual]
                snap.pttForcedReason = .txTimeout
                snap.pttLatched = [.manual]
                call(env, snap)
            }
            + both("levels-open") { env in
                env.defaults.set(true, forKey: "ui.spectrumExpanded")
                receiving(env)
            }.map(\.tallOnPhone)
            + spectrum3D
            + both("dialpad-open") { env in
                env.defaults.set(true, forKey: "ui.dtmfExpanded")
                call(env)
            }.map(\.tallOnPhone)
            + both("p25-receiving") { p25Receiving($0) }
            + networkRow
            + updateAvailable
    }

    /// The Update button beside the version, and under it in a window too
    /// narrow for both.
    static var updateAvailable: [ShotState] {
        let usual = both("update-available") { $0.pretendUpdate() }
        let narrow = both("update-available-narrow", size: narrowSize) { $0.pretendUpdate() }
            .filter { $0.scheme == .light }
        return (usual + narrow).map { $0.only([.mac]) }
    }

    /// Every network on offer in a window too narrow for segments, so that the
    /// network picker is a row: closed, and with its list open.
    static var networkRow: [ShotState] {
        both("main-networks", size: narrowSize, everyNetwork)
            + [(ColorScheme.light, "light"), (.dark, "dark")].map { scheme, suffix in
                ShotState(
                    name: "main-networks-open-\(suffix)", scheme: scheme, size: narrowSize,
                    setup: everyNetwork,
                    view: { env in
                        AnyView(
                            popover(env).environment(
                                \.astarShownState, AstarShownState(opensPickers: true)))
                    })
            }
    }

    @MainActor
    private static func everyNetwork(_ env: ShotEnvironment) {
        var snap = ShotStation.idle
        snap.dstarAvailable = true
        snap.ysfAvailable = true
        snap.nxdnAvailable = true
        snap.dmrAvailable = true
        snap.p25Available = true
        env.station.snapshot = snap
        env.session.poll()
        env.dialer.networkRaw = Network.p25.rawValue
    }

    /// Made-up EchoLink stations, one of each status: numbers no real node
    /// has, and the placeholder callsign.
    static let echolinkMadeUpStations = [
        EchoLinkStationEntry(
            call: "*PICTURE*", description: "Conference for the picture check", node: 9_990_001,
            kind: .conference, status: .online),
        EchoLinkStationEntry(
            call: callsign, description: "Picture check, at the desk", node: 9_990_002,
            kind: .user, status: .busy),
        EchoLinkStationEntry(
            call: "\(callsign)-R", description: "Picture check repeater", node: 9_990_003,
            kind: .repeater, status: .unknown),
    ]

    /// Tall enough for Quick settings with every row it can show.
    static let quickSettingsSize = CGSize(width: mainSize.width, height: 1400)
    static let quickSettingsPhoneSize = CGSize(width: phoneSize.width, height: 1750)

    /// Quick settings with two microphones of one name, and that name chosen:
    /// astar can open neither, so the picker is ringed and marked. Then the
    /// warning where it has the least room: the Mac window at its narrowest,
    /// and large text. (A real iPhone lists no devices, so it never warns; its
    /// picture is here for the large text.)
    static var sameNameDevices: [ShotState] {
        func state(
            _ name: String, size: CGSize = mainSize, textSize: DynamicTypeSize = .large
        ) -> ShotState {
            ShotState(
                name: name, scheme: .light, size: size,
                setup: { env in
                    env.defaults.set(true, forKey: "ui.quickSettingsExpanded")
                    env.defaults.set(clashingInput, forKey: "audio.input")
                    env.deviceSource.plugIn(input: clashingInput)
                },
                view: { AnyView(popover($0).environment(\.dynamicTypeSize, textSize)) }
            ).tallOnPhone
        }
        return [
            state("quick-settings-same-name-light"),
            state("quick-settings-same-name-narrow-light", size: narrowSize).only([.mac]),
            state("quick-settings-same-name-large-light", textSize: .accessibility3)
                .only([.phone]),
        ]
    }

    /// The screens with the most controls on them, and the two searches.
    static var openPanes: [ShotState] {
        both("quick-settings-open", size: quickSettingsSize) { env in
            env.defaults.set(true, forKey: "ui.quickSettingsExpanded")
            call(env)
            env.session.setVoxEnabled(true)
        }.map { state in
            // `tallOnPhone` stops short of the VOX card.
            var state = state
            state.phoneSizeOverride = quickSettingsPhoneSize
            return state
        }
            + sameNameDevices
            + both("config-card-open", size: settingsSize) { env in
                savedHeadset(env)
                env.setups.focusNewID = headsetSetup.id
            }
            + both("reflectors-open") { env in
                // The pane searches once, as it opens, so it opens after
                // the sync. With no AllStar nodes to prefer it lists every
                // network's reflectors.
                env.reflectorFetcher.payload = Data(threeReflectorFeed.utf8)
                env.allstarFetcher.payload = Data(emptyAllStarFeed.utf8)
                env.track {
                    _ = try? await env.allstar.sync(trigger: .manual)
                    _ = try? await env.reflectors.sync(trigger: .manual)
                    env.navigation.pane = .reflectors
                }
            }
            + both("echolink-stations") { env in
                env.station.echolinkList = echolinkMadeUpStations
                echolinkLoggedIn(env)
                env.navigation.pane = .echolinkStations
            }
    }

    /// The search pane with every network in its filter: P25's "In testing"
    /// makes that menu its widest. AllStar nodes have a list of their own.
    static var everyNetworkSearch: [ShotState] {
        func search(
            _ name: String, size: CGSize = mainSize, echolink: Bool = true,
            preferred: DirectorySearchNetwork? = nil, textSize: DynamicTypeSize = .large
        ) -> [ShotState] {
            [(ColorScheme.light, "light"), (.dark, "dark")].map { scheme, suffix in
                ShotState(
                    name: "\(name)-\(suffix)", scheme: scheme, size: size,
                    setup: { env in
                        env.station.snapshot.p25Available = true
                        env.session.poll()
                        if echolink {
                            env.station.echolinkList = echolinkMadeUpStations
                            echolinkLoggedIn(env)
                        }
                        env.reflectorFetcher.payload = Data(fourReflectorFeed.utf8)
                        env.allstarFetcher.payload = Data(threeAllStarFeed.utf8)
                        env.track {
                            _ = try? await env.allstar.sync(trigger: .manual)
                            _ = try? await env.reflectors.sync(trigger: .manual)
                            // The pane searches as it opens.
                            env.navigation.pane = .reflectors
                        }
                    },
                    view: { _ in
                        AnyView(
                            EveryNetworkSearch(preferred: preferred)
                                .environment(\.dynamicTypeSize, textSize))
                    })
            }
        }
        let narrow =
            search("reflectors-every-network-310", size: narrowSize)
            + search("reflectors-p25-310", size: narrowSize, echolink: false)
        let large =
            search("reflectors-every-network-large", textSize: .accessibility3)
            + search("reflectors-allstar-large", preferred: .allstar, textSize: .accessibility3)
        return search("reflectors-every-network") + narrow.map { $0.only([.mac]) }
            + large.filter { $0.scheme == .light }.map { state in
                var state = state.only([.phone])
                state.phoneSizeOverride = CGSize(width: phoneSize.width, height: 1900)
                return state
            }
    }

    /// One picture per Settings section, that section open and the rest
    /// folded. From `shown`, so a new section is drawn without an edit
    /// here. Then the vocoder pickers as a build with vocals shows them.
    static var settings: [ShotState] {
        SettingsSectionID.shown.flatMap { id in
            let states = both("settings-\(id.rawValue)", size: settingsSize) { env in
                openSettings(env, expanded: id)
            }
            return id == .spectrum ? states.map(\.tallEnoughForSpectrum) : states
        }
            + both("settings-spectrum-rainbow", size: settingsSize) { env in
                env.defaults.set(RidgeColors.rainbow.rawValue, forKey: RidgeColors.key)
                openSettings(env, expanded: .spectrum)
            }.map(\.tallEnoughForSpectrum)
            + spectrumSettingsFits
            + both("settings-radioid-off", size: settingsSize) {
                radioIDSettings($0, on: false)
            }.filter { $0.name.hasSuffix("-light") }
            + both("settings-radioid-synced", size: settingsSize) {
                radioIDSettings($0, on: true)
            }.filter { $0.name.hasSuffix("-light") }
            + both("settings-radioid-error", size: settingsSize) {
                radioIDSettings($0, on: true, failure: "radioid fetch failed: http status 503")
            }.filter { $0.name.hasSuffix("-dark") }
            + both("settings-vocoders-vocals", size: settingsSize) { vocalsVocoders($0) }
            + both("settings-hardware-sticks", size: settingsSize) { env in
                env.pretendSticks()
                openSettings(env, expanded: .hardware)
            }
            + both("settings-hardware-chosen-missing", size: settingsSize) { env in
                env.pretendSticks(
                    chosen: "SHOTDV33",
                    notice: "The stick you chose (DVstick 33) is not plugged in, "
                        + "so astar is using Automatic.")
                openSettings(env, expanded: .hardware)
            }
            + both("settings-hardware-detected", size: settingsSize) { env in
                env.pretendNewStickPluggedIn()
                openSettings(env, expanded: .hardware)
            }
            + both("settings-hardware-xombe", size: settingsSize) { env in
                env.pretendXombePluggedIn()
                openSettings(env, expanded: .hardware)
            }
            + both("settings-vocoders-m17-missing", size: settingsSize) { env in
                env.pretendM17ReferenceMissing()
                openSettings(env, expanded: .vocoders)
            }
            + both("settings-vocoders-dongle", size: settingsSize) { env in
                env.pretendDongleConnected()
                openSettings(env, expanded: .vocoders)
            }
    }

    /// The favorite with a talk timer of its own, and the default one on.
    @MainActor
    static func customTalkTimer(_ env: ShotEnvironment) {
        env.defaults.set(true, forKey: TalkTimerDefaults.enabledKey)
        for entry in env.session.directoryFavorites() {
            env.session.directorySetTalkTimer(id: entry.id, enabled: true, seconds: 180)
        }
    }

    /// Settings on a phone at an accessibility text size: every section's
    /// header, then some of them open.
    static var largeTextSettings: [ShotState] {
        func large(
            _ name: String, _ open: Set<SettingsSectionID>,
            _ setup: @escaping @MainActor (ShotEnvironment) -> Void = { _ in }
        ) -> ShotState {
            var state = ShotState(
                name: name, scheme: .light, size: phoneSize,
                setup: { env in
                    setup(env)
                    for id in SettingsSectionID.allCases {
                        env.settingsDisclosure.setExpanded(id, open.contains(id))
                    }
                    env.navigation.pane = .settings
                },
                view: { AnyView(popover($0).environment(\.dynamicTypeSize, .accessibility3)) })
            state.platforms = [.phone]
            state.phoneSizeOverride = CGSize(width: phoneSize.width, height: 2700)
            return state
        }
        return [
            large("settings-folded-large-light", []),
            large("settings-logins-large-light", [.echolink, .dmr], savedPasswords),
            large("settings-favorites-large-light", [.favorites, .recording], customTalkTimer),
        ]
    }

    /// A page of the wizard with fields and a search pane, on a phone at an
    /// accessibility text size.
    static var largeTextPanes: [ShotState] {
        (setupWizard + openPanes)
            .filter { ["wizard-allstar-light", "reflectors-open-light"].contains($0.name) }
            .map { usual in
                var state = ShotState(
                    name: usual.name.replacingOccurrences(of: "-light", with: "-large-light"),
                    scheme: usual.scheme, size: usual.size, setup: usual.setup,
                    view: {
                        AnyView(usual.view($0).environment(\.dynamicTypeSize, .accessibility3))
                    })
                state.platforms = [.phone]
                state.phoneSizeOverride = CGSize(width: phoneSize.width, height: 1500)
                return state
            }
    }

    /// The headset config, in use, with a Bluetooth button that is linked.
    @MainActor
    static func linkedConfig(_ env: ShotEnvironment, deviceID: String, name: String) {
        bluetoothSearching(env, deviceID: deviceID, name: name)
        var setup = headsetSetup
        setup.bluetoothPTT = BluetoothPTTSpec(deviceID: deviceID)
        env.setups.update(setup)
        env.setups.apply(id: setup.id)
        env.setups.focusNewID = setup.id
        env.bluetooth.centralAdapterChanged(.on)
        bluetoothConnect(env, name: name)
    }

    /// Parts of Settings that take a press to reach: a favorite with its own
    /// talk timer, a Bluetooth button's part of a config, and Export's sheet.
    static var settingsExtras: [ShotState] {
        both("settings-favorites-custom", size: settingsSize) { env in
            customTalkTimer(env)
            openSettings(env, expanded: .favorites)
        }.filter { $0.name.hasSuffix("-light") }
            + both("config-card-bluetooth", size: settingsSize) { env in
                // Before the config is applied, which attaches the button: one
                // that is not confirmed by then stays "not set up".
                linkedConfig(env, deviceID: bluetoothDeviceID, name: bluetoothName)
                openSettings(env, expanded: .savedConfigs)
            }.map {
                var state = $0
                state.phoneSizeOverride = CGSize(width: phoneSize.width, height: 2000)
                return state
            }
            + [(ColorScheme.light, "light"), (.dark, "dark")].map { scheme, suffix in
                ShotState(
                    name: "config-export-\(suffix)", scheme: scheme,
                    size: CGSize(width: 390, height: 480), setup: { _ in },
                    view: { _ in
                        AnyView(
                            ConfigTransferView(directoryRevision: .constant(0)).exportSheet
                                .background(Color.windowBackground))
                    })
            }
    }

    /// The AllStarLink account in Settings with Advanced open, showing the
    /// sign-in method.
    static var signIn: [ShotState] {
        [
            signInState("sign-in-method-light", .light),
            signInState("sign-in-method-dark", .dark),
        ]
    }

    private static func signInState(
        _ name: String, _ scheme: ColorScheme,
        _ setup: @escaping @MainActor (ShotEnvironment) -> Void = { _ in }
    ) -> ShotState {
        ShotState(
            name: name, scheme: scheme, size: settingsSize,
            setup: { env in
                env.signInAdvancedOpen = true
                openSettings(env, expanded: .account)
                setup(env)
            },
            view: { popover($0) })
    }

    /// An AllStarLink account and a TGIF password, saved, so Settings
    /// shows their Test buttons. The Settings pane builds its own stores;
    /// `ShotEnvironment` has put those in memory, and this refuses to
    /// write anywhere else.
    @MainActor
    static func savedPasswords(_ env: ShotEnvironment) {
        precondition(ProcessStorage.keychainIsInMemory, "this would write the real Keychain")
        try? KeychainCredentialStore().save(
            Credentials(portalUser: callsign, portalPass: madeUpPassword))
        try? KeychainDmrPasswordStore().save(madeUpPassword, system: "tgif")
        env.session.dmrRadioID = dmrRadioID
    }

    /// The Test buttons, before anything was tested, in the Settings pane;
    /// then each section on its own with results to show.
    static var settingsTests: [ShotState] {
        both("settings-account-saved", size: settingsSize) { env in
            savedPasswords(env)
            openSettings(env, expanded: .account)
        }
            + both("settings-dmr-saved", size: settingsSize) { env in
                savedPasswords(env)
                openSettings(env, expanded: .dmr)
            }
            + [(ColorScheme.light, "light"), (.dark, "dark")].flatMap { scheme, suffix in
                [
                    signInTested(
                        "sign-in-tested-\(suffix)", scheme,
                        [.wtOnly: .ok, .appAuthOnly: .refused]
                    ),
                    // The two longest sentences, for the wrapping.
                    signInTested(
                        "sign-in-tested-long-\(suffix)", scheme,
                        [.wtOnly: .rateLimited, .appAuthOnly: .noToken]),
                    dmrTested("dmr-tested-\(suffix)", scheme, .accepted),
                    dmrTested("dmr-tested-refused-\(suffix)", scheme, .passwordRefused),
                ]
            }
    }

    private static func signInTested(
        _ name: String, _ scheme: ColorScheme, _ outcomes: [PortalAuth: SignInTestOutcome]
    ) -> ShotState {
        ShotState(
            name: name, scheme: scheme, size: signInTestedSize, setup: { _ in },
            view: { _ in
                AnyView(
                    CredentialsView(
                        store: InMemoryCredentialStore(
                            Credentials(portalUser: callsign, portalPass: madeUpPassword)),
                        tests: SettingsTestRuns(
                            results: outcomes.mapValues { .signIn(.success($0)) })
                    )
                    .padding(16)
                    .frame(
                        width: signInTestedSize.width, height: signInTestedSize.height,
                        alignment: .topLeading
                    )
                    // Without it the dark picture is light text on nothing.
                    .background(Color.windowBackground))
            })
    }

    private static func dmrTested(
        _ name: String, _ scheme: ColorScheme, _ outcome: DMRLoginOutcome
    ) -> ShotState {
        ShotState(
            name: name, scheme: scheme, size: dmrTestedSize,
            setup: { env in
                env.session.dmrRadioID = dmrRadioID
                env.settingsDisclosure.setExpanded(.dmr, true)
            },
            view: { _ in
                AnyView(
                    List {
                        DmrSettingsView(
                            store: InMemoryDmrPasswordStore(["tgif": madeUpPassword]),
                            tests: SettingsTestRuns(
                                results: ["tgif": .dmrLogin(.success(outcome))]))
                    }
                    .listStyle(.inset)
                    // The iPhone's taller controls would push the result out.
                    .frame(
                        width: dmrTestedSize.width,
                        height: AstarMetrics.touchTarget > 0 ? 600 : dmrTestedSize.height))
            })
    }

    // MARK: - DMR talkgroup picker

    static let dmrTalkgroupSearchSize = CGSize(width: 300, height: 360)

    /// One DMR master with a published list, so the main panel shows the
    /// network, the talkgroup button and a filled talkgroup.
    static let dmrFeed = """
        {"api_version": "v1", "attribution": "Fixed reflector data for the picture check.",
         "client_refresh_days": 7, "count": 1, "generated": "2026-01-01",
         "reflectors": [
          {"id": "TGIF-Check", "name": "Picture Check DMR", "network": "dmr",
           "country": "US", "source": "dvref",
           "dial": {"kind": "mmdvm", "system": "tgif", "host": "dmr.invalid",
                    "port": 62031, "requires": ["dmr_id", "password"]},
           "talkgroups": "/tgif.json"}
         ]}
        """

    /// Forty made-up talkgroups: no real network publishes these.
    static let dmrMadeUpTalkgroups: [DmrTalkgroup] =
        [
            DmrTalkgroup(tg: 91, name: "Test Worldwide"),
            DmrTalkgroup(tg: 93, name: "Test North America"),
        ]
        + (1...38).map { n in
            DmrTalkgroup(
                tg: UInt32(3100 + n), name: n % 5 == 0 ? "Test Region \(n)" : "Local Net \(n)")
        }

    static let dmrMadeUpCredit = "Talkgroup list: made up for the picture check (CC BY 4.0)"

    @MainActor
    static func dmrTalkgroupsSeeded(_ env: ShotEnvironment) {
        var available = ShotStation.idle
        available.dmrAvailable = true
        env.station.snapshot = available
        env.session.poll()
        env.dialer.networkRaw = Network.dmr.rawValue
        syncReflectors(env, dmrFeed)
        env.session.dmrTalkgroups["tgif"] = dmrMadeUpTalkgroups
        env.session.dmrTalkgroupCredits["tgif"] = dmrMadeUpCredit
        // What the autofill would have put there: the newest remembered one.
        env.dialer.target = DmrDialText.compose(address: "TGIF-Check", talkgroup: "91", timeslot: 2)
    }

    static var dmrTalkgroups: [ShotState] {
        both("main-dmr-talkgroups-menu", size: mainSize, dmrTalkgroupsSeeded)
            + [(ColorScheme.light, "light"), (.dark, "dark")].map { scheme, suffix in
                ShotState(
                    name: "dmr-talkgroup-search-\(suffix)", scheme: scheme,
                    size: dmrTalkgroupSearchSize, setup: { _ in },
                    view: { _ in
                        AnyView(
                            DmrTalkgroupSearchView(
                                sections: DmrTalkgroupPicker.sections(
                                    published: dmrMadeUpTalkgroups, used: [93, 91]),
                                total: dmrMadeUpTalkgroups.count, credit: dmrMadeUpCredit,
                                initialQuery: "Test", onPick: { _ in }
                            )
                            .frame(
                                width: dmrTalkgroupSearchSize.width,
                                height: dmrTalkgroupSearchSize.height
                            )
                            .background(Color.windowBackground))
                    })
            }
    }

    // MARK: - Setup wizard

    /// The wizard at its ideal width, and at the window's narrowest.
    static let wizardSize = CGSize(width: 390, height: 760)
    static let wizardNarrowSize = CGSize(width: 310, height: 760)

    /// Open the wizard from its first step and show its pane.
    @MainActor
    static func openWizard(_ env: ShotEnvironment) {
        env.wizard.open()
        env.navigation.pane = .setupWizard
    }

    /// A run that reached Ready: Sound saved as this Mac's microphone and
    /// speakers, Push-to-talk skipped, and AllStarLink, M17 and NXDN
    /// ticked. AllStarLink and M17 are ready; NXDN has no ID, so it is not
    /// set up.
    @MainActor
    static func wizardAtReady(_ env: ShotEnvironment) {
        openWizard(env)
        let wizard = env.wizard
        wizard.go(to: .sound)
        wizard.soundKind = .builtIn
        wizard.continueStep()
        wizard.skipStep()
        wizard.ticked = [.allstar, .m17, .nxdn]
        wizard.continueStep()
        wizard.go(to: .ready)
    }

    /// One wizard state at both widths, in both schemes.
    static func wizardBoth(
        _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> [ShotState] {
        both(name, size: wizardSize, setup)
            // A narrow Mac window; a phone has one width, drawn above.
            + both("\(name)-310", size: wizardNarrowSize, setup).map { $0.only([.mac]) }
    }

    /// The Sound step showing `kind`, with someone talking into the
    /// microphone so the level bar has something to show.
    @MainActor
    static func wizardAtSound(_ env: ShotEnvironment, _ kind: SoundKind) {
        env.station.snapshot.inputDB = -16
        env.session.poll()
        openWizard(env)
        env.wizard.go(to: .sound)
        env.wizard.soundKind = kind
    }

    /// The Push-to-talk step after the Sound step saved `kind`.
    @MainActor
    static func wizardAtPushToTalk(_ env: ShotEnvironment, _ kind: SoundKind) {
        openWizard(env)
        let wizard = env.wizard
        wizard.go(to: .sound)
        wizard.soundKind = kind
        if kind == .uci150 {
            wizard.uciInput = "USB Audio Device"
            wizard.uciOutput = "USB Audio Device"
            wizard.confirmUCI150()
        }
        wizard.continueStep()
    }

    static var setupWizard: [ShotState] {
        wizardBoth("wizard-callsign") { openWizard($0) }
            + wizardBoth("wizard-callsign-empty") { env in
                openWizard(env)
                env.wizard.callsignDraft = ""
            }
            + wizardBoth("wizard-sound-builtin") { wizardAtSound($0, .builtIn) }
            + wizardBoth("wizard-sound-uci150") { env in
                env.pretendUCI150PluggedIn()
                wizardAtSound(env, .uci150)
            }
            + wizardBoth("wizard-sound-no-builtin-mic") { env in
                env.pretendNoBuiltInMicrophone()
                wizardAtSound(env, .headset)
            }
            + wizardBoth("wizard-sound-mic-refused") { env in
                env.microphone.status = .refused
                wizardAtSound(env, .builtIn)
            }
            + wizardBoth("wizard-ptt-uci150") { env in
                env.pretendUCI150PluggedIn()
                wizardAtPushToTalk(env, .uci150)
            }
            + wizardBoth("wizard-ptt-choose") { env in
                wizardAtPushToTalk(env, .builtIn)
                env.wizard.pttButtonDraft = BLEButtonDevices.all.first?.id
            }
            + wizardBoth("wizard-ptt-system-default") { env in
                openWizard(env)
                env.wizard.go(to: .pushToTalk)
            }
            + wizardBoth("wizard-ready") { wizardAtReady($0) }
            + wizardBoth("wizard-networks") { env in
                openWizard(env)
                env.wizard.ticked = [.allstar, .m17, .dstar, .dmr]
                env.wizard.go(to: .networks)
            }
            + wizardBoth("wizard-allstar") { wizardAtNetwork($0, .allstar) }
            + wizardBoth("wizard-allstar-saved") { env in
                precondition(
                    ProcessStorage.keychainIsInMemory, "this would write the real Keychain")
                try? KeychainCredentialStore().save(
                    Credentials(portalUser: callsign, portalPass: madeUpPassword))
                wizardAtNetwork(env, .allstar)
                // What a pressed Test shows. No test runs: the result is
                // handed in.
                env.wizard.allstarTests = SettingsTestRuns(
                    results: [.wtOnly: .signIn(.success(.ok))])
            }
            + wizardBoth("wizard-echolink") { wizardAtNetwork($0, .echolink) }
            + wizardBoth("wizard-dstar-software") { wizardAtNetwork($0, .dstar) }
            + wizardBoth("wizard-dmr") { env in
                try? env.dmrPasswords.save(madeUpPassword, system: "tgif")
                try? env.dmrPasswords.save(madeUpPassword, system: "freedmr")
                env.session.dmrRadioID = dmrRadioID
                wizardAtNetwork(env, .dmr)
            }
            + wizardBoth("wizard-nxdn") { wizardAtNetwork($0, .nxdn) }
            + wizardBoth("wizard-dongles") { env in
                env.pretendDongleConnected()
                openWizard(env)
                env.wizard.ticked = [.allstar, .dmr]
                env.wizard.go(to: .dongles)
            }
            + hardwareDetectedNarrow
    }

    /// The wizard on `network`'s own page, with only that network ticked.
    @MainActor
    static func wizardAtNetwork(_ env: ShotEnvironment, _ network: Network) {
        openWizard(env)
        env.wizard.ticked = [network]
        env.wizard.go(to: .network(network))
    }

    /// The detected-stick list at the wizard's narrowest width, with one
    /// made-up stick waiting for its click.
    static var hardwareDetectedNarrow: [ShotState] {
        let size = CGSize(width: 310, height: 340)
        return [(ColorScheme.light, "light"), (.dark, "dark")].map { scheme, suffix in
            ShotState(
                name: "hardware-detected-310-\(suffix)", scheme: scheme, size: size,
                setup: { $0.pretendNewStickPluggedIn() },
                view: { _ in
                    AnyView(
                        VocoderStickList()
                            .padding(16)
                            .frame(width: size.width, height: size.height, alignment: .top)
                            .background(Color.windowBackground))
                }
            ).only([.mac])
        }
    }

    // MARK: - Send Picture

    static let sendSheetSize = CGSize(width: 400, height: 580)

    /// The image the states choose, as a file's bytes.
    private static let pictureFile: Data = {
        let (width, height) = (320, 256)
        let file = NSMutableData()
        guard
            let provider = CGDataProvider(
                data: ShotStation.testImage(width: width, height: height) as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                bytesPerRow: width * 3, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent),
            let destination = CGImageDestinationCreateWithData(
                file, UTType.png.identifier as CFString, 1, nil)
        else { preconditionFailure("the test image could not be made") }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return file as Data
    }()

    /// On a call, with Show Send Picture on.
    @MainActor
    static func sendOffered(_ env: ShotEnvironment) {
        env.session.sstvSettings.sendShown = true
        call(env)
    }

    /// On a call that can't carry a picture.
    @MainActor
    static func sendBlocked(_ env: ShotEnvironment) {
        env.session.sstvSettings.sendShown = true
        try? env.session.connect(node: "M17-002 A", network: .m17)
        env.station.snapshot = ShotStation.answered
        env.session.poll()
    }

    /// Logged in to EchoLink, with whoever `ShotStation` lists.
    @MainActor
    static func echolinkLoggedIn(_ env: ShotEnvironment) {
        env.station.echolink = EchoLinkState(login: .loggedIn, callsign: callsign)
        env.station.snapshot.echolinkLoggedIn = true
        env.session.poll()
    }

    /// On an EchoLink call to the test server's number, which reaches
    /// only `ShotStation`.
    @MainActor
    static func sendOfferedOnEchoLink(_ env: ShotEnvironment) {
        env.session.sstvSettings.sendShown = true
        echolinkLoggedIn(env)
        try? env.session.connect(node: "9999", network: .echolink)
        var snap = ShotStation.answered
        snap.echolinkLoggedIn = true
        snap.echolinkActive = true
        env.station.snapshot = snap
        env.session.poll()
    }

    /// Wait for `condition`, for work the session does on its own queue.
    @MainActor
    private static func wait(until condition: () -> Bool) async {
        while !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    /// The sheet with an image chosen, its preview up.
    @MainActor
    static func openSheet(
        _ env: ShotEnvironment, mode: String? = nil, image: Bool = true
    ) -> SstvSendSheet {
        let sheet = SstvSendSheet(session: env.session)
        env.pictureSheet = sheet
        if let mode { sheet.mode = sheet.modes.first { $0.name == mode } }
        if image {
            sheet.choose(data: pictureFile, name: "sunset.png")
            env.track { await wait { !sheet.isPreparing } }
        }
        return sheet
    }

    /// A picture handed to `ShotStation`, which says it has got as far as
    /// `phase`. Nothing is sent: there is no engine here.
    @MainActor
    static func sendingPicture(_ env: ShotEnvironment, _ phase: PictureSendState.Phase) {
        sendOffered(env)
        env.station.picture = phase
        let sheet = openSheet(env)
        env.track {
            await wait { sheet.canSend }
            var started = false
            sheet.send { started = true }
            await wait { started }
            if case .sending = phase {
                env.station.snapshot.ptt = true
                env.station.snapshot.pttSources = [.picture]
                env.station.snapshot.txDB = ShotStation.txDB60
            }
            env.session.poll()
        }
    }

    static func sent(_ seconds: Double) -> PictureSendState.Phase {
        .sending(mode: "Scottie 2", sentSecs: seconds, totalSecs: 76.5)
    }

    /// The sheet on its own, as it looks once presented.
    private static func sheetState(
        _ name: String, _ scheme: ColorScheme,
        _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> ShotState {
        ShotState(
            name: name, scheme: scheme, size: sendSheetSize, setup: setup,
            view: { env in
                guard let sheet = env.pictureSheet else { return AnyView(EmptyView()) }
                return AnyView(
                    SstvSendSheetView(sheet: sheet, onClose: {})
                        .frame(
                            width: sendSheetSize.width, height: sendSheetSize.height,
                            alignment: .top
                        )
                        .background(Color.windowBackground))
            })
    }

    private static func bothSheets(
        _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> [ShotState] {
        [
            sheetState("\(name)-light", .light, setup),
            sheetState("\(name)-dark", .dark, setup),
        ]
    }

    /// The Send Picture screens: a phone has no sender, so only the Mac draws them.
    static var sendPicture: [ShotState] {
        sendPictureStates.map { $0.only([.mac]) }
    }

    private static var sendPictureStates: [ShotState] {
        both("settings-sstv-advanced", size: settingsSize) { env in
            env.defaults.set(true, forKey: "sstv.advanced.expanded")
            env.session.sstvSettings.sendShown = true
            openSettings(env, expanded: .sstv)
        }
            + both("sstv-send-ready") { sendOffered($0) }
            + both("sstv-send-blocked") { sendBlocked($0) }
            + both("sstv-send-starting") { sendingPicture($0, sent(1)) }
            + both("sstv-send-progress") { sendingPicture($0, sent(32)) }
            + both("sstv-send-ended") {
                sendingPicture($0, .ended(mode: "Scottie 2", end: .sent))
            }
            + bothSheets("sstv-sheet-empty") { env in
                sendOffered(env)
                _ = openSheet(env, image: false)
            }
            + bothSheets("sstv-sheet-ready") { env in
                sendOffered(env)
                _ = openSheet(env)
            }
            + bothSheets("sstv-send-testcard") { env in
                sendOffered(env)
                env.session.operatorCallsign = "AJ7XX"
                let sheet = openSheet(env, mode: "Martin 1", image: false)
                sheet.useTestImage()
                env.track { await wait { !sheet.isPreparing && sheet.preview != nil } }
            }
            + bothSheets("sstv-sheet-warnings") { env in
                sendOfferedOnEchoLink(env)
                _ = openSheet(env, mode: "PD180")
            }
    }

    /// Every state, for every platform.
    public static var all: [ShotState] {
        mainPanel + openPanes + everyNetworkSearch + settings + settingsExtras
            + largeTextSettings + signIn + settingsTests + micAnalyzer + sendPicture
            + setupWizard + largeTextPanes + dmrTalkgroups + phoneOnly + phoneCalls
            + [largeTextSpectrum] + tightAudio + largeTextPanel + ControlGallery.states
    }

    /// The states the Mac draws.
    public static var mac: [ShotState] { all.filter { $0.platforms.contains(.mac) } }

    /// The states the iPhone draws.
    public static var phone: [ShotState] { all.filter { $0.platforms.contains(.phone) } }

    /// The change checks the iPhone runs.
    public static var phoneChangeChecks: [ShotChangeCheck] {
        changeChecks.filter { $0.platforms.contains(.phone) }
    }

    /// The call spectrum with text at an accessibility size, where the 2D / 3D
    /// switch has the least room beside the trace. The Mac has no such setting.
    static var largeTextSpectrum: ShotState {
        ShotState(
            name: "levels-open-large-light", scheme: .light, size: mainSize,
            setup: { env in
                env.defaults.set(true, forKey: "ui.spectrumExpanded")
                receiving(env)
            },
            view: { AnyView(popover($0).environment(\.dynamicTypeSize, .accessibility3)) }
        ).tallOnPhone.only([.phone])
    }

    /// The headset config, applied, with every row it can show: a mic profile,
    /// a monitor and VOX on. An `input` that is not plugged in keeps it from
    /// being put to use.
    @MainActor
    static func everyAudioRow(_ env: ShotEnvironment, input: String = ShotStation.inputs[1]) {
        env.session.saveMicProfile(
            MicProfile(
                id: "shots-mic", name: "Shack mic", deviceName: ShotStation.inputs[1],
                characterizationJSON: "{}"))
        var setup = headsetSetup
        setup.inputDevice = input
        setup.micProfileID = "shots-mic"
        setup.monitorDevice = ShotStation.outputs[1]
        setup.voxEnabled = true
        env.setups.update(setup)
        env.setups.apply(id: setup.id)
        env.setups.focusNewID = setup.id
    }

    /// Quick settings and a config's card where they have the least room: in the
    /// Mac window at its narrowest, and on a phone at an accessibility text size.
    /// The phone's Quick settings is drawn without the rest of the main panel,
    /// which `largeTextPanel` draws.
    static var tightAudio: [ShotState] {
        let narrow = CGSize(width: narrowSize.width, height: settingsSize.height)
        let quickSettings: @MainActor (ShotEnvironment) -> Void = { env in
            env.defaults.set(true, forKey: "ui.quickSettingsExpanded")
            everyAudioRow(env)
        }
        let card: @MainActor (ShotEnvironment) -> Void = { env in
            everyAudioRow(env, input: "Old Headset")
            openSettings(env, expanded: .savedConfigs)
        }
        var large = [
            ShotState(
                name: "quick-settings-large-light", scheme: .light, size: phoneSize,
                setup: quickSettings,
                view: { _ in
                    AnyView(
                        ScrollView { QuickConfigView(networkContext: .allstar).padding(10) }
                            .background(Color.windowBackground)
                            .environment(\.dynamicTypeSize, .accessibility3))
                }),
            ShotState(
                name: "config-card-open-large-light", scheme: .light, size: phoneSize,
                setup: card,
                view: { AnyView(popover($0).environment(\.dynamicTypeSize, .accessibility3)) }),
        ]
        for index in large.indices {
            large[index].platforms = [.phone]
            large[index].phoneSizeOverride = CGSize(width: phoneSize.width, height: 2600)
        }
        return both("quick-settings-open-310", size: narrow, quickSettings).map { $0.only([.mac]) }
            + both("config-card-open-310", size: narrow, card).map { $0.only([.mac]) } + large
    }

    /// The main panel on a phone at the largest text sizes: the largest of the
    /// usual ones and two of the accessibility ones.
    static var largeTextPanel: [ShotState] {
        let sizes: [(String, DynamicTypeSize)] = [
            ("xxxl", .xxxLarge), ("ax3", .accessibility3), ("ax5", .accessibility5),
        ]
        let screens: [(String, CGFloat, @MainActor (ShotEnvironment) -> Void)] = [
            ("idle", phoneTallHeight, { _ in }),
            ("call", phoneTallHeight, { receiving($0) }),
            ("p25", phoneTallHeight, everyNetwork),
            ("p25-call", phoneTallHeight, { p25Receiving($0) }),
            ("dmr", phoneTallHeight, dmrTalkgroupsSeeded),
            ("echolink-call", 2000, { sendOfferedOnEchoLink($0) }),
            (
                // A callsign, which is longer than the number dialed.
                "echolink-callsign", 2000,
                { env in
                    sendOfferedOnEchoLink(env)
                    env.station.echolink = EchoLinkState(
                        login: .loggedIn, callsign: callsign, link: .connected,
                        peer: "\(callsign)-R")
                    env.session.poll()
                }
            ),
            (
                // Any taller and the simulator draws nothing but black.
                "open", 2700,
                { env in
                    env.defaults.set(true, forKey: "ui.dtmfExpanded")
                    env.defaults.set(true, forKey: "ui.quickSettingsExpanded")
                    everyAudioRow(env)
                    call(env)
                }
            ),
        ]
        return screens.flatMap { screen, height, setup in
            sizes.map { suffix, textSize in
                var state = ShotState(
                    name: "panel-\(screen)-\(suffix)-light", scheme: .light, size: phoneSize,
                    setup: setup,
                    view: { AnyView(popover($0).environment(\.dynamicTypeSize, textSize)) })
                state.platforms = [.phone]
                state.phoneSizeOverride = CGSize(width: phoneSize.width, height: height)
                return state
            }
        }
    }

    /// An M17 call, whose badges are the widest a usual text size has to fit,
    /// and the card of a config that uses the M600, whose extra keys a phone
    /// cannot read and so must not offer.
    static var phoneCalls: [ShotState] {
        let states = [
            ShotState(
                name: "m17-receiving-light", scheme: .light, size: phoneSize,
                setup: { m17Receiving($0) }, view: { popover($0) }),
            ShotState(
                name: "m17-receiving-ax3-light", scheme: .light, size: phoneSize,
                setup: { m17Receiving($0) },
                view: { AnyView(popover($0).environment(\.dynamicTypeSize, .accessibility3)) }),
            ShotState(
                name: "config-card-m600-light", scheme: .light, size: phoneSize,
                setup: { env in
                    linkedConfig(env, deviceID: PushToTalkStep.m600ID, name: m600Name)
                    openSettings(env, expanded: .savedConfigs)
                },
                view: { popover($0) }),
        ]
        let heights: [CGFloat] = [phoneSize.height, phoneTallHeight, 2000]
        return zip(states, heights).map { state, height in
            var state = state
            state.platforms = [.phone]
            state.phoneSizeOverride = CGSize(width: phoneSize.width, height: height)
            return state
        }
    }

    /// Pictures only a phone has. `phone-landscape` is a call being received
    /// on a phone turned on its side, where the panel must scroll rather
    /// than clip. `phone-sstv-settings` is Settings → SSTV with the Show Send
    /// Picture switch set on, which a phone must still not offer.
    static var phoneOnly: [ShotState] {
        [(ColorScheme.light, "light"), (.dark, "dark")].flatMap { scheme, suffix in
            [
                ShotState(
                    name: "phone-landscape-\(suffix)", scheme: scheme,
                    size: phoneLandscapeSize,
                    setup: { receiving($0) }, view: { popover($0) }
                ),
                ShotState(
                    name: "phone-sstv-settings-\(suffix)", scheme: scheme, size: settingsSize,
                    setup: { env in
                        env.defaults.set(true, forKey: "sstv.advanced.expanded")
                        env.session.sstvSettings.sendShown = true
                        openSettings(env, expanded: .sstv)
                    },
                    view: { popover($0) }
                ),
            ].map { state -> ShotState in
                var state = state
                state.platforms = [.phone]
                // Landscape is its own size; the settings list is as tall as
                // on the Mac, so the SSTV section is in the picture.
                state.phoneSizeOverride =
                    state.name.hasPrefix("phone-landscape")
                    ? state.size : CGSize(width: phoneSize.width, height: settingsSize.height)
                return state
            }
        }
    }

    // MARK: - Change checks

    private static func state(_ name: String) -> ShotState {
        guard let state = all.first(where: { $0.name == name }) else {
            preconditionFailure("no picture state named \(name)")
        }
        return state
    }

    public static var changeChecks: [ShotChangeCheck] {
        let head: [ShotChangeCheck] = [
            ShotChangeCheck(
                name: "status-changes", before: state("idle-light"),
                mutate: { call($0) }, target: state("connected-light")),
            ShotChangeCheck(
                name: "p25-talker-changes",
                before: ShotState(
                    name: "p25-earlier-talker-light", scheme: .light, size: mainSize,
                    setup: { p25Receiving($0, talker: p25EarlierTalker) },
                    view: { popover($0) }),
                mutate: { env in
                    env.station.p25 = p25State(talker: p25Talker)
                    env.session.poll()
                },
                target: state("p25-receiving-light")),
            ShotChangeCheck(
                name: "rx-meter-moves", before: state("connected-light"),
                mutate: { env in
                    // What `receiving` dials with, applied to a live call.
                    env.station.snapshot.rxDB = ShotStation.rxDB86
                    env.station.snapshot.remotePTT = true
                    env.session.poll()
                },
                target: state("receiving-light")),
            ShotChangeCheck(
                name: "tx-enabled-toggles",
                before: ShotState(
                    name: "tx-disabled-light", scheme: .light, size: mainSize,
                    setup: { env in
                        call(env)
                        env.session.setTxDisabled(true)
                    },
                    view: { popover($0) }),
                mutate: { $0.session.setTxDisabled(false) },
                target: state("connected-light")),
            ShotChangeCheck(
                // A Settings field bound to the session (`@Bindable`)
                // follows a write made outside the field.
                name: "callsign-changes", before: state("settings-operator-light"),
                mutate: { $0.session.operatorCallsign = "K1ABC" },
                target: settingsState("settings-operator-k1abc-light") { env in
                    openSettings(env, expanded: .operatorIdentity)
                    env.session.operatorCallsign = "K1ABC"
                }),
            ShotChangeCheck(
                name: "settings-section-opens",
                before: ShotState(
                    name: "settings-folded-light", scheme: .light, size: settingsSize,
                    setup: { openSettings($0, expanded: nil) },
                    view: { popover($0) }),
                mutate: { $0.settingsDisclosure.setExpanded(.transmit, true) },
                target: state("settings-transmit-light")),
            ShotChangeCheck(
                name: "vocoder-choice-changes", before: state("settings-vocoders-light"),
                mutate: { $0.vocoders.setDStarVocoder(.software) },
                target: settingsState("settings-vocoders-software-light") { env in
                    openSettings(env, expanded: .vocoders)
                    env.vocoders.setDStarVocoder(.software)
                },
                // The phone slices of the engine carry no software D-Star
                // vocoder (`build-xcframework.sh`), so the choice is refused
                // there and nothing could change.
                only: [.mac]),
            ShotChangeCheck(
                name: "sign-in-method-changes",
                before: state("sign-in-method-light"),
                mutate: { $0.session.setSignInMethod(.appAuthOnly) },
                target: signInState("sign-in-method-appauth-light", .light) { env in
                    env.session.setSignInMethod(.appAuthOnly)
                }),
            ShotChangeCheck(
                // The picker and the caption under it.
                name: "p25-vocoder-choice-changes",
                before: state("settings-vocoders-vocals-light"),
                mutate: { $0.vocoders.setP25Vocoder(.vocals) },
                target: settingsState("settings-vocoders-p25-vocals-light") { env in
                    vocalsVocoders(env)
                    env.vocoders.setP25Vocoder(.vocals)
                }),
            ShotChangeCheck(
                // The engine's fallback sentence reaches the Vocoders
                // section through the session's poll, on a live link.
                name: "p25-vocoder-notice-appears",
                before: settingsState("settings-vocoders-p25-linked-light") { env in
                    p25Receiving(env)
                    openSettings(env, expanded: .vocoders)
                },
                mutate: { env in
                    env.station.p25 = p25State(
                        talker: p25Talker, vocoderNotice: p25VocoderNotice)
                    env.session.poll()
                },
                target: settingsState("settings-vocoders-p25-notice-light") { env in
                    p25Receiving(env)
                    env.station.p25 = p25State(
                        talker: p25Talker, vocoderNotice: p25VocoderNotice)
                    env.session.poll()
                    openSettings(env, expanded: .vocoders)
                }),
            ShotChangeCheck(
                // In Settings, not the search pane: the pane caches its
                // rows and re-runs the search only when the AllStar
                // index changes, so a reflector sync landing while it is
                // open does not reach its list (a gap that predates the
                // move to Observation).
                name: "directory-fills",
                before: settingsState("settings-no-reflectors-light") { env in
                    openSettings(env, expanded: .reflectorDirectory)
                    syncReflectors(env, emptyReflectorFeed)
                },
                mutate: { syncReflectors($0, threeReflectorFeed) },
                target: settingsState("settings-three-reflectors-light") { env in
                    openSettings(env, expanded: .reflectorDirectory)
                    syncReflectors(env, threeReflectorFeed)
                }),
            ShotChangeCheck(
                name: "allstar-directory-fills",
                before: searchState("search-no-allstar-light") { env in
                    syncAllStar(env, emptyAllStarFeed)
                },
                mutate: { syncAllStar($0, threeAllStarFeed) },
                target: searchState("search-three-allstar-light") { env in
                    syncAllStar(env, threeAllStarFeed)
                }),
            ShotChangeCheck(
                name: "bluetooth-status-changes",
                before: mainState("bluetooth-searching-light") { bluetoothSearching($0) },
                mutate: { bluetoothConnect($0) },
                target: mainState("bluetooth-connected-light") { env in
                    bluetoothSearching(env)
                    bluetoothConnect(env)
                }),
            ShotChangeCheck(
                name: "meter-peak-moves", before: state("transmitting-light"),
                mutate: { env in
                    // Only the level moves: the key is already down, so
                    // nothing on the session changes, only CallMeters.
                    env.station.snapshot.txDB = ShotStation.txDBLoud
                    env.station.snapshot.inputDB = ShotStation.txDBLoud
                    env.session.poll()
                },
                target: mainState("transmitting-loud-light") { env in
                    var snap = ShotStation.answered
                    snap.ptt = true
                    snap.pttSources = [.manual]
                    snap.txDB = ShotStation.txDBLoud
                    snap.inputDB = ShotStation.txDBLoud
                    call(env, snap)
                }),
            ShotChangeCheck(
                name: "navigation-switches", before: state("idle-light"),
                mutate: { $0.navigation.pane = .reflectors },
                target: searchState("search-open-light") { _ in }),
            ShotChangeCheck(
                // The poll timer reads the station's receive spectrum;
                // only CallSpectrum carries it to the canvas.
                name: "spectrum-updates", before: state("levels-open-light"),
                mutate: { $0.station.rxSpectrumPeak = ShotStation.rxSpectrumPeakQuiet },
                target: tallMainState("levels-open-quiet-light") { env in
                    env.defaults.set(true, forKey: "ui.spectrumExpanded")
                    env.station.rxSpectrumPeak = ShotStation.rxSpectrumPeakQuiet
                    receiving(env)
                }),
            spectrum3DUpdates,
            spectrum3DLive,
            spectrum3DFloor,
            spectrum3DColors,
            spectrum3DLook,
            ShotChangeCheck(
                // Ten more samples land in the graph's history: the trace
                // scrolls left by ten steps. The graph reads the history
                // and nothing else, so only it can carry the move.
                name: "level-graph-scrolls", before: state("levels-open-light"),
                mutate: { appendTenLevels($0) },
                target: tallMainState("levels-open-scrolled-light") { env in
                    env.defaults.set(true, forKey: "ui.spectrumExpanded")
                    receiving(env)
                    appendTenLevels(env)
                }),
            ShotChangeCheck(
                // A second device reporting the selected input's name
                // appears: the duplicate-name warning under the dial card
                // reads the monitor's list.
                name: "device-list-changes",
                before: tallMainState("device-selected-light") { env in
                    env.defaults.set(clashingInput, forKey: "audio.input")
                },
                mutate: { $0.deviceSource.plugIn(input: clashingInput) },
                target: tallMainState("device-clash-light") { env in
                    env.defaults.set(clashingInput, forKey: "audio.input")
                    env.deviceSource.plugIn(input: clashingInput)
                }),
            ShotChangeCheck(
                name: "setup-selection-changes",
                before: settingsState("setups-headset-saved-light") { savedHeadset($0) },
                mutate: { $0.setups.apply(id: headsetSetup.id) },
                target: settingsState("setups-headset-applied-light") { env in
                    savedHeadset(env)
                    env.setups.apply(id: headsetSetup.id)
                }),
            ShotChangeCheck(
                // The selected config is edited to name another input and
                // applied again: its id does not change, but Quick
                // settings must re-read the devices it stored.
                name: "setup-reapply-resyncs",
                before: tallMainState("quick-settings-usb-light") {
                    quickSettingsOnHeadset($0, input: clashingInput)
                },
                mutate: { applyHeadset($0, input: ShotStation.inputs[0]) },
                target: tallMainState("quick-settings-builtin-light") {
                    quickSettingsOnHeadset($0, input: ShotStation.inputs[0])
                }),
        ]
        let tail: [ShotChangeCheck] = [
            ShotChangeCheck(
                name: "mic-analyzer-updates", before: state("mic-analyzer-light"),
                mutate: { $0.micAnalyzer.vm.harmonicComb = true },
                target: ShotState(
                    name: "mic-analyzer-comb-light", scheme: .light, size: analyzerSize,
                    setup: { env in
                        env.navigation.pane = .micAnalyzer
                        env.micAnalyzer.vm.harmonicComb = true
                    },
                    view: { popover($0) })),
            micAnalyzer3DUpdates,
            micAnalyzer3DThreshold,
            micAnalyzer3DLook,
            ShotChangeCheck(
                name: "picture-progress-moves",
                before: mainState("sstv-send-earlier-light") { sendingPicture($0, sent(12)) },
                mutate: { env in
                    env.station.picture = sent(32)
                    env.sessionClock.advance(by: 1)
                    env.session.poll()
                },
                target: state("sstv-send-progress-light")),
            ShotChangeCheck(
                // The size, the duration and the preview's shape follow
                // the mode.
                name: "picture-mode-changes", before: state("sstv-sheet-ready-light"),
                mutate: { env in
                    guard let sheet = env.pictureSheet else { return }
                    sheet.mode = sheet.modes.first { $0.name == "Robot 36" }
                    env.track { await wait { !sheet.isPreparing } }
                },
                target: sheetState("sstv-sheet-robot36-light", .light) { env in
                    sendOffered(env)
                    _ = openSheet(env, mode: "Robot 36")
                }),
        ]
        return head + serialStatusChecks + tail
    }

    /// The serial settings view's change check. A phone has no serial, so it has none.
    private static var serialStatusChecks: [ShotChangeCheck] {
        #if os(macOS)
            [
                ShotChangeCheck(
                    // Serial has no opener here, so enabling it only fails
                    // and starts retrying: the status line says so. Drawn in
                    // SerialView, the one view that shows that status.
                    name: "serial-status-changes",
                    before: serialState("serial-off-light") { _ in },
                    mutate: { $0.serial.setEnabled(true) },
                    target: serialState("serial-retrying-light") { $0.serial.setEnabled(true) })
            ]
        #else
            []
        #endif
    }

    #if os(macOS)
        /// The serial settings view on its own, with `setup` run first.
        private static func serialState(
            _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
        ) -> ShotState {
            ShotState(
                name: name, scheme: .light, size: serialSize, setup: setup,
                view: { _ in
                    // A fixed frame: the view's own width follows what it
                    // shows, and the live and fresh pictures must match.
                    AnyView(
                        SerialView()
                            .padding(16)
                            .frame(
                                width: serialSize.width, height: serialSize.height,
                                alignment: .topLeading))
                })
        }
    #endif

    /// A light-scheme state used only by a change check, not drawn as a
    /// picture of its own.
    /// Ten loud receive samples on top of the fixed level history.
    private static func appendTenLevels(_ env: ShotEnvironment) {
        for i in 0..<10 {
            env.levelHistory.history.append(tx: -60, rx: -12 - Float(i))
        }
    }

    private static func mainState(
        _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> ShotState {
        ShotState(
            name: name, scheme: .light, size: mainSize, setup: setup,
            view: { popover($0) })
    }

    /// `mainState`, as tall on a phone as the content needs, for a check whose
    /// change sits below the first screenful.
    private static func tallMainState(
        _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> ShotState {
        mainState(name, setup).tallOnPhone
    }

    private static func settingsState(
        _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> ShotState {
        ShotState(
            name: name, scheme: .light, size: settingsSize, setup: setup,
            view: { popover($0) })
    }

    /// The directory search pane, with `setup` run first.
    private static func searchState(
        _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> ShotState {
        ShotState(
            name: name, scheme: .light, size: mainSize,
            setup: { env in
                setup(env)
                env.navigation.pane = .reflectors
            },
            view: { popover($0) })
    }
}

/// The search pane with the network it opens on; nil lists every reflector.
private struct EveryNetworkSearch: View {
    let preferred: DirectorySearchNetwork?
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        VStack(spacing: 0) {
            if navigation.pane == .reflectors {
                ReflectorSearchPane(preferredNetwork: preferred, onBack: {}, onSelect: { _, _ in })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.windowBackground)
    }
}
