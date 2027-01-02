// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

#if os(macOS)
    import AstarSerial
#endif

/// Every object the app's views read, built so that none of them can reach
/// anything real. One environment draws one picture state (or one change
/// check), then `tearDown()` throws it away.
///
/// What "nothing real" means, object by object:
/// - Preferences: a fresh suite `astar.shots.<uuid>` in the temporary
///   folder, through `ProcessStorage.isolate`, so every default store and
///   every `@AppStorage` reads it rather than `com.aj7hr.astar`. Removed at
///   tear-down.
/// - Keychain: an in-memory backend (the same `isolate` call).
/// - Station: `ShotStation`, fixed answers, no engine.
/// - Bluetooth: `ShotBLECentral`, which does nothing, and a ticker that
///   never fires. The controller is attached only by the change check
///   that draws the Bluetooth chip, and then builds only that no-op
///   central; every link event it sees is fed by hand.
/// - A button's extra keys: a reader that opens no HID device, a speaker
///   that says nothing, and an Input Monitoring check that never asks.
/// - Serial: no opener, and fixed empty port lists. Enabling it only
///   fails to open, and tear-down stops the retry that starts.
/// - Audio devices: fixed lists, no CoreAudio listener, no probe. A
///   change check can add a name and announce it, as a hotplug would.
/// - New versions: a checker that nothing asks to check, over a fetcher that
///   never connects.
/// - Vocoders: an enroller that lists nothing and opens nothing.
/// - Directories: a small fixed feed in memory, and a fetcher that never
///   connects (it hands back a fixed feed from memory when a change check
///   asks it to).
@MainActor
public final class ShotEnvironment {
    /// The clock every injectable `now` reads: 2026-01-01 12:00:00 UTC.
    static let frozenNow = Date(timeIntervalSince1970: 1_767_268_800)

    /// The session's clock: `frozenNow`, until a change check moves it on.
    /// The session reads a picture's progress at most every half second,
    /// so on a clock that never moves it would read it only once.
    let sessionClock = ShotClock()
    /// The Send Picture sheet's model, for the states that draw the sheet
    /// and the ones that send with it.
    var pictureSheet: SstvSendSheet?

    let suiteName: String
    let defaults: UserDefaults
    let station = ShotStation()
    public let session: CallSession
    var meters: CallMeters { session.meters }
    let navigation = AppNavigation()
    let settingsDisclosure: SettingsDisclosure
    private(set) var vocoders: VocoderSettings
    /// Whether the AllStarLink account's Advanced part is drawn open.
    var signInAdvancedOpen = false
    let reflectors: ReflectorDirectory
    /// Never selects in a picture; if something did, the fetcher is offline.
    let dmrTalkgroups = DmrTalkgroupDirectory(
        cacheDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-shots-dmr-\(UUID().uuidString)"),
        fetcher: ShotFeedFetcher())
    /// The RadioID download over an in-memory store: no network, no file.
    let radioIDStore = ShotRadioIDStore()
    let radioID: RadioIDSync
    let allstar: AllStarDirectory
    /// What a sync of either directory receives. Empty until a change
    /// check hands one a feed; then a sync adopts it, from memory.
    let reflectorFetcher = ShotFeedFetcher()
    let allstarFetcher = ShotFeedFetcher()
    /// What the Bluetooth controller would build a central with. Kept so
    /// the self-test can check its type without the controller using it.
    public let bluetoothCentralFactory: @MainActor () -> BLECentralDriving
    let bluetooth: BluetoothPTTController
    /// The dial field, on the throwaway preferences.
    let dialer: Dialer
    /// Never attached, and built on parts that do nothing.
    let remoteKeys: RemoteKeysController
    #if os(macOS)
        let serial: SerialController
        /// Asks only when a state calls `pretendUpdate`, and then its fetcher
        /// answers from memory. "0.1.37-beta" is made up like the rest, so
        /// that a release does not change what a picture shows.
        let updates: UpdateChecker
        let updateFetcher = ShotFeedFetcher()
        private static let updateRunningVersion = "0.1.37-beta"
    #endif
    let deviceMonitor: AudioDeviceMonitor
    /// The monitor's device lists, which a change check can add to.
    let deviceSource = ShotAudioDeviceSource()
    let setups: SetupController
    let micAnalyzer: MicAnalyzerController
    /// The setup wizard's state. Made on first use, so it reads the
    /// vocoder list a state's setup may have replaced.
    lazy var wizard: SetupWizardModel = {
        let model = SetupWizardModel(
            session: session, setups: setups, vocoders: vocoders, bluetooth: bluetooth,
            builtInAudio: builtInAudio, microphone: microphone,
            credentials: KeychainCredentialStore(), dmrPasswords: dmrPasswords,
            defaults: defaults, navigation: navigation, dialer: dialer)
        #if os(macOS)
            model.serial = serial
        #endif
        return model
    }()
    /// The session's DMR passwords, in memory. The wizard saves to and
    /// reads the same one, as the app's both reach the one Keychain.
    let dmrPasswords = InMemoryDmrPasswordStore()
    /// This Mac's own devices as the wizard sees them: a MacBook's, until
    /// a state says otherwise. Read from nothing real.
    let builtInAudio = ShotBuiltInAudio()
    /// Microphone permission as the wizard sees it. Never asks macOS.
    let microphone = ShotMicrophone()
    /// What the serial port listing answers. Lists nothing real.
    #if os(macOS)
        let serialPorts = ShotSerialPortListing()
    #endif
    var micCharacterization: MicCharacterization { micAnalyzer.vm }
    /// The level graph's history: 120 fixed samples through the graph's
    /// own 40-sample window. A change check appends to it.
    let levelHistory = LevelGraphFixedHistory(ShotCatalog.levelHistory)
    /// The 3D spectrum's thirty fixed ridges and live line. The change checks
    /// add readings.
    let spectrumHistory = SpectrumFixedHistory(ShotCatalog.spectrumHistory)

    /// How many pieces of work a state started that its picture must
    /// wait for, such as a directory sync. The renderer turns the run
    /// loop until this is zero before it checks the picture holds still:
    /// on a busy machine a sync can take longer than the settle time,
    /// and a picture that held still before the sync landed is the old
    /// screen, not the one the state describes.
    public private(set) var pendingWork = 0

    /// Run `work` on the main actor, counted in `pendingWork` until it
    /// finishes.
    func track(_ work: @escaping @MainActor () async -> Void) {
        pendingWork += 1
        Task { @MainActor in
            await work()
            self.pendingWork -= 1
        }
    }

    public init() {
        // Named by a path in the temporary folder, so the suite's file is
        // made there and not in ~/Library/Preferences.
        suiteName =
            Self.suiteFolder
            .appendingPathComponent("astar.shots.\(UUID().uuidString)").path
        // suite-guard-ok: a path in this process's temporary folder
        defaults = ProcessStorage.isolate(suiteName: suiteName)
        ShotCatalog.seed(defaults)

        let clock = { ShotEnvironment.frozenNow }
        session = CallSession(
            station: station, hasCredentials: true,
            dmrPasswords: dmrPasswords,
            echolinkPasswords: InMemoryEchoLinkCredentialStore(),
            userDefaults: defaults, pictureSendingCompiled: true,
            now: { [sessionClock] in sessionClock.now })
        settingsDisclosure = SettingsDisclosure(defaults: defaults)
        vocoders = VocoderSettings(
            store: UserDefaultsVocoderTrustStore(defaults), enroller: NoVocoderEnroller(),
            now: clock, dstarDefaults: defaults, vocalsCompiled: false)
        // No debounce: a change check syncs twice inside one frozen
        // minute.
        reflectors = ReflectorDirectory(
            storage: ShotDirectoryStorage(feed: ShotCatalog.reflectorFeed),
            fetcher: reflectorFetcher,
            configuration: ReflectorDirectory.Configuration(manualSyncInterval: 0),
            now: clock)
        allstar = AllStarDirectory(
            storage: ShotDirectoryStorage(feed: ShotCatalog.allstarFeed),
            fetcher: allstarFetcher,
            configuration: AllStarDirectory.Configuration(manualSyncInterval: 0),
            now: clock)
        radioID = RadioIDSync(
            store: radioIDStore, settings: UserDefaultsRadioIDSettingsStore(defaults))
        let factory: @MainActor () -> BLECentralDriving = { ShotBLECentral() }
        bluetoothCentralFactory = factory
        bluetooth = BluetoothPTTController(
            centralFactory: factory,
            store: UserDefaultsBluetoothPTTLocalStore(defaults),
            ticker: ShotBLETicker())
        let dialer = Dialer(session: session, defaults: defaults)
        self.dialer = dialer
        let session = self.session
        remoteKeys = RemoteKeysController(
            session: session, dialer: dialer,
            cycler: RepeaterCycler(
                favorites: { session.directoryFavorites() },
                isAvailable: { dialer.isAvailable($0) }, defaults: defaults),
            speaker: ShotSpeaker(), reader: NoRemoteKeysReader(), ticker: ShotBLETicker(),
            clockMS: { 0 }, saveOutputGain: { _ in }, defaults: defaults,
            accessCheck: { .unknown }, requestAccess: {})
        #if os(macOS)
            serial = SerialController(
                store: UserDefaultsSerialSettingsStore(defaults),
                profileStore: UserDefaultsHardwareProfileStore(defaults),
                opener: nil, ports: serialPorts)
            updates = UpdateChecker(
                runningVersion: Self.updateRunningVersion, defaults: defaults,
                fetcher: updateFetcher, now: clock)
        #endif
        deviceMonitor = AudioDeviceMonitor(session: session, source: deviceSource)
        setups = SetupController(store: UserDefaultsSetupStore(defaults))
        micAnalyzer = MicAnalyzerController(session: session, navigation: navigation)

        // The same wiring the app does at launch, minus everything that
        // reaches outside: no status item, no main menu, no announcer, no
        // directory sync, no EchoLink login.
        session.reflectorIndex = reflectors.index
        session.allstarIndex = allstar.index
        #if os(macOS)
            setups.attach(session: session, serial: serial, bluetooth: bluetooth)
            serial.attach(to: session)
        #else
            setups.attach(session: session, bluetooth: bluetooth)
        #endif
        session.poll()
    }

    /// Pretend this build has the vocals vocoder, so Settings → Vocoders
    /// offers it for D-Star and shows P25's picker. Call it from a
    /// state's setup, before its view is made. Only the settings object
    /// is told: no vocals code is in a plain build, and none runs here.
    func pretendVocalsBuild() {
        vocoders = VocoderSettings(
            store: UserDefaultsVocoderTrustStore(defaults), enroller: NoVocoderEnroller(),
            now: { ShotEnvironment.frozenNow }, dstarDefaults: defaults,
            softwareVocoderCompiled: true, p25Compiled: true, vocalsCompiled: true)
    }

    /// Pretend this Mac cannot open the Codec 2 reference, with the
    /// reference saved as M17's choice: the greyed-out entry and the
    /// orange "won't connect" line. Only the settings object is told.
    func pretendM17ReferenceMissing() {
        M17VocoderPreference.save(.codec2, defaults)
        vocoders = VocoderSettings(
            store: UserDefaultsVocoderTrustStore(defaults), enroller: NoVocoderEnroller(),
            now: { ShotEnvironment.frozenNow }, dstarDefaults: defaults,
            vocalsCompiled: false, m17ReferenceAvailable: false)
    }

    /// Pretend a stick on the trusted list is plugged in, so the
    /// dongle-only rows show "Dongle found". The serial is made up and
    /// the listing is a fixed answer: nothing is scanned or opened.
    func pretendDongleConnected() {
        let stick = VocoderCandidate(serial: "SHOTSTICK1", port: "/dev/cu.usbserial-SHOTSTICK1")
        let store = UserDefaultsVocoderTrustStore(defaults)
        store.save([
            TrustedVocoder(
                serial: stick.serial, prodid: "AMBE3000R",
                model: "DVstick 30 / ThumbDV-class", lastSeen: nil)
        ])
        vocoders = VocoderSettings(
            store: store, enroller: ListedVocoderEnroller(listed: [stick]),
            now: { ShotEnvironment.frozenNow }, dstarDefaults: defaults, vocalsCompiled: false)
        vocoders.refresh()
    }

    /// Pretend three trusted sticks: a DVstick 30 and a xombe stick
    /// plugged in, a DVstick 33 not. With `chosen` set the engine's list
    /// says that stick was asked for and cannot be used, and says so in
    /// its notice. The serials are made up and the listing is a fixed
    /// answer: nothing is scanned or opened.
    func pretendSticks(chosen: String? = nil, notice: String? = nil) {
        let dv30 = VocoderCandidate(
            serial: "SHOTDV30", port: "/dev/cu.usbserial-SHOTDV30",
            product: "AMBE3000R", kind: "dvsi-3000")
        let xombe = VocoderCandidate(
            serial: "SHOTXOMBE", port: "/dev/cu.usbmodem-SHOTXOMBE",
            product: "xombe_stick", kind: "xombe-3000")
        let store = UserDefaultsVocoderTrustStore(defaults)
        store.save([
            TrustedVocoder(
                serial: dv30.serial, prodid: "AMBE3000R", model: "DVstick 30", lastSeen: nil),
            TrustedVocoder(
                serial: xombe.serial, prodid: "xombe_stick", model: "xombe stick",
                lastSeen: nil),
            TrustedVocoder(
                serial: "SHOTDV33", prodid: "AMBE3003", model: "DVstick 33", lastSeen: nil),
        ])
        let report = VocoderStickReport(
            choice: chosen ?? "auto", notice: notice,
            sticks: [
                VocoderStickRow(
                    serial: dv30.serial, port: dv30.port, attached: true, kind: dv30.kind,
                    label: "DVstick 30", supported: true, active: chosen == nil),
                VocoderStickRow(
                    serial: xombe.serial, port: xombe.port, attached: true,
                    kind: xombe.kind, label: "xombe stick", supported: true, active: false),
                VocoderStickRow(
                    serial: "SHOTDV33", attached: false, kind: nil, label: nil,
                    supported: nil, active: false),
            ])
        defaults.set(chosen ?? "auto", forKey: StickChoiceSettings.key)
        vocoders = VocoderSettings(
            store: store, enroller: ListedVocoderEnroller(listed: [dv30, xombe]),
            now: { ShotEnvironment.frozenNow }, dstarDefaults: defaults, vocalsCompiled: false,
            stickReporter: { report })
        vocoders.refresh()
        vocoders.refreshStickReport()
    }

    /// Pretend an AMBE-class USB device nobody has added yet is plugged
    /// in, so the detected-stick list has one waiting for its click. The serial is made
    /// up and the listing is a fixed answer: nothing is opened.
    func pretendNewStickPluggedIn() {
        let stick = VocoderCandidate(
            serial: "SHOTSTICK2", port: "/dev/cu.usbserial-SHOTSTICK2",
            product: "DV Stick 30", kind: "dvsi", usbID: "0403:6015")
        vocoders = VocoderSettings(
            store: UserDefaultsVocoderTrustStore(defaults),
            enroller: ListedVocoderEnroller(listed: [stick]),
            now: { ShotEnvironment.frozenNow }, dstarDefaults: defaults, vocalsCompiled: false)
        vocoders.refresh()
    }

    /// Pretend a xombe stick was plugged in and trusted by itself, with one
    /// FTDI stick detected beside it and still waiting for the click. The
    /// serials are made up and the listing is a fixed answer: nothing is
    /// opened and the live enroller is never called.
    func pretendXombePluggedIn() {
        let xombe = VocoderCandidate(
            serial: "SHOTXOMBE2", port: "/dev/cu.usbmodem-SHOTXOMBE2",
            product: "xombe_stick", kind: "xombe", usbID: "2e8a:0009")
        let ftdi = VocoderCandidate(
            serial: "SHOTDV30B", port: "/dev/cu.usbserial-SHOTDV30B",
            product: "DV Stick 30", kind: "dvsi", usbID: "0403:6015")
        let store = UserDefaultsVocoderTrustStore(defaults)
        store.save([
            TrustedVocoder(
                serial: xombe.serial, prodid: "xombe_stick", model: "xombe stick",
                lastSeen: nil)
        ])
        vocoders = VocoderSettings(
            store: store, enroller: ListedVocoderEnroller(listed: [xombe, ftdi]),
            now: { ShotEnvironment.frozenNow }, dstarDefaults: defaults, vocalsCompiled: false)
        vocoders.refresh()
    }

    /// Pretend a UCI150 is in the USB list. The path is made up and the
    /// controller has no opener, so nothing can be opened.
    func pretendUCI150PluggedIn() {
        #if os(macOS)
            serialPorts.detected = "/dev/cu.usbmodem-shots"
        #endif
    }

    /// Pretend `version` has been published, newer than the one running. The
    /// checker reads a list from memory, and the picture waits for it.
    func pretendUpdate(_ version: String = "0.1.38-beta") {
        #if os(macOS)
            func release(_ version: String, _ ordinal: Int) -> String {
                """
                {"version": "\(version)", "ordinal": \(ordinal), "release_url":
                 "https://github.com/rcludwick/astar/releases/tag/v\(version)"}
                """
            }
            let newest = release(version, 2)
            updateFetcher.payload = Data(
                """
                {"schema": 1, "current": \(newest),
                 "releases": [\(newest), \(release(Self.updateRunningVersion, 1))]}
                """.utf8)
            let updates = updates
            track { await updates.checkIfDue() }
        #endif
    }

    /// Pretend this is a Mac with no microphone of its own, like a Mac
    /// mini, with a headset plugged in. Call it before the wizard opens.
    func pretendNoBuiltInMicrophone() {
        builtInAudio.builtInInput = nil
        builtInAudio.builtInOutput = "Mac mini Speakers"
        deviceSource.replace(
            inputs: ["Jabra Evolve2 65", "USB Audio Device"],
            outputs: ["Mac mini Speakers", "Jabra Evolve2 65", "USB Audio Device"])
    }

    /// Every shared object, as the views get them. Built on each call, so
    /// it follows `vocoders` and the wizard when a state replaces them.
    var objects: AppObjects {
        #if os(macOS)
            AppObjects(
                session: session, reflectors: reflectors, dmrTalkgroups: dmrTalkgroups,
                allstar: allstar, bluetooth: bluetooth, remoteKeys: remoteKeys, dialer: dialer,
                setups: setups, micAnalyzer: micAnalyzer, deviceMonitor: deviceMonitor,
                navigation: navigation, vocoders: vocoders, radioID: radioID, wizard: wizard,
                serial: serial, updates: updates)
        #else
            AppObjects(
                session: session, reflectors: reflectors, dmrTalkgroups: dmrTalkgroups,
                allstar: allstar, bluetooth: bluetooth, remoteKeys: remoteKeys, dialer: dialer,
                setups: setups, micAnalyzer: micAnalyzer, deviceMonitor: deviceMonitor,
                navigation: navigation, vocoders: vocoders, radioID: radioID, wizard: wizard)
        #endif
    }

    /// `content` with every environment object the app hands its views,
    /// the throwaway preferences behind `@AppStorage`, `scheme`, and no
    /// animation anywhere.
    public func wrap<Content: View>(_ content: Content, scheme: ColorScheme) -> AnyView {
        AnyView(
            content
                .appObjects(objects)
                .environment(settingsDisclosure)
                .environment(\.levelGraphFixedHistory, levelHistory)
                .environment(\.spectrumFixedHistory, spectrumHistory)
                // The pictures must not depend on the machine having a GPU,
                // and a Metal layer would not show in them anyway.
                .environment(\.ridgeRenderer, .shapes)
                .environment(\.signInAdvancedOpen, signInAdvancedOpen)
                .defaultAppStorage(defaults)
                .environment(\.colorScheme, scheme)
                .transaction { transaction in
                    transaction.disablesAnimations = true
                    transaction.animation = nil
                }
        )
    }

    /// The checks that this environment holds nothing live: the station is
    /// the stand-in, Bluetooth built no central, serial holds no port, and
    /// the preferences suite is the throwaway one. Read by the renderer's
    /// self-test, which cannot see these internals from outside the module.
    public func inertnessChecks() -> [(String, Bool)] {
        let central = bluetoothCentralFactory()
        var checks: [(String, Bool)] = [
            ("session station is a ShotStation", session.isDriving(ShotStation.self)),
            ("Bluetooth central is the no-op one", central is ShotBLECentral),
            ("Bluetooth controller has built no central", !bluetooth.hasCentral),
        ]
        #if os(macOS)
            checks += [
                ("serial controller holds no open port", serial.openPortCount == 0),
                ("serial controller was built with no opener", !serial.canOpen),
                ("no update check was made", updateFetcher.fetches == 0),
            ]
        #endif
        return checks
    }

    /// Whether the process is using this environment's preferences suite, and
    /// that suite is a `astar.shots.*` one in the temporary folder. Only true
    /// for the environment made last, since each one takes the process over.
    public var suiteIsShots: Bool {
        ProcessStorage.defaultsSuiteName == suiteName
            && suiteName.hasPrefix(FileManager.default.temporaryDirectory.path)
            && (suiteName as NSString).lastPathComponent.hasPrefix("astar.shots.")
    }

    /// Whether the Send Picture sheet is up and ready to send, or `nil`
    /// when no sheet is up.
    public var pictureSheetCanSend: Bool? { pictureSheet?.canSend }

    /// Stop every timer this environment started and delete its
    /// preferences suite.
    public func tearDown() {
        session.stop()
        // A change check enables serial; with no opener that only fails
        // and starts a retry loop, which this stops.
        #if os(macOS)
            if serial.settings.enabled { serial.setEnabled(false) }
        #endif
        micCharacterization.stop()
        deviceMonitor.stopTrackingReadiness()
        defaults.removePersistentDomain(forName: suiteName)
        // Flush now: the process exits straight after the last picture,
        // before the preferences daemon would get round to it.
        CFPreferencesAppSynchronize(suiteName as CFString)
    }

    /// Where this process's preferences suites are kept, made on first use
    /// and removed when the process exits, which also covers an environment
    /// that nothing tore down.
    private static let suiteFolder: URL = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-shots-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: ShotEnvironment.suiteFolder) }
        return url
    }()
}

/// A clock that stands still until it is told to move.
final class ShotClock {
    private(set) var now = ShotEnvironment.frozenNow

    func advance(by seconds: TimeInterval) { now += seconds }
}

/// A Bluetooth central that does nothing at all. It never builds a
/// `CBCentralManager`, so it can never raise the Bluetooth prompt.
@MainActor
final class ShotBLECentral: BLECentralDriving {
    weak var delegate: BLECentralDelegate?
    func powerUp() {}
    func retrievePeripherals(identifiers: [UUID], connectedWithService service: String)
        -> [BLEPeripheralRef]
    { [] }
    func startScan() {}
    func stopScan() {}
    func connect(_ id: UUID, epoch: UInt32, service: String) {}
    func subscribe(_ id: UUID, epoch: UInt32, service: String, characteristic: String) {}
    func readRSSI(_ id: UUID, epoch: UInt32) {}
    func cancelConnection(_ id: UUID) {}
    func shutdown() {}
}

/// A ticker that never fires, so a picture of an attached button holds
/// still: no renewals, no probes.
final class ShotBLETicker: BluetoothPTTTicker {
    func start(everyMS: UInt32, _ tick: @escaping @MainActor () -> Void) {}
    func stop() {}
}

/// Says nothing.
final class ShotSpeaker: SpokenPrompt {
    func speak(_ text: String) {}
}

#if os(macOS)
    /// No serial ports, and no autodetected one unless a state sets
    /// `detected` to a made-up path. `others` are plugged in beside it.
    final class ShotSerialPortListing: SerialPortListing {
        var detected: String?
        var others: [String] = []
        private(set) var autodetectCalls = 0
        func autodetect(over transport: Transport) -> String? {
            autodetectCalls += 1
            return detected
        }
        func usbSerialPorts() -> [String] { (others + [detected].compactMap { $0 }).sorted() }
    }
#endif

/// A MacBook's own microphone and speakers, by the fixed device names.
final class ShotBuiltInAudio: BuiltInAudioDevices {
    var builtInInput: String? = ShotStation.inputs[0]
    var builtInOutput: String? = ShotStation.outputs[0]
}

/// Microphone permission with a fixed answer. Asking changes nothing and
/// shows no prompt.
final class ShotMicrophone: MicrophoneAuthorizing {
    var status: MicrophoneAccess = .granted
    func request() async -> Bool { status == .granted }
}

/// The fixed device lists, every device ready, and no CoreAudio
/// listener. `plugIn(input:)` adds a name and tells the monitor, on its
/// own queue, the way CoreAudio's hotplug listener would.
final class ShotAudioDeviceSource: AudioDeviceSource, @unchecked Sendable {
    private let lock = NSLock()
    private var inputs = ShotStation.inputs
    private var outputs = ShotStation.outputs
    private var watcher: (queue: DispatchQueue, onChange: @Sendable () -> Void)?

    func devices() -> (inputs: [String], outputs: [String]) {
        lock.withLock { (inputs, outputs) }
    }

    func watchDeviceList(on queue: DispatchQueue, _ onChange: @escaping @Sendable () -> Void)
        -> () -> Void
    {
        lock.withLock { watcher = (queue, onChange) }
        return { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.watcher = nil }
        }
    }

    /// A capture device named `name` appears.
    func plugIn(input name: String) {
        let watcher = lock.withLock {
            inputs.append(name)
            return self.watcher
        }
        if let watcher { watcher.queue.async { watcher.onChange() } }
    }

    /// Swap both lists, as plugging a different set of devices would.
    func replace(inputs newInputs: [String], outputs newOutputs: [String]) {
        let watcher = lock.withLock {
            inputs = newInputs
            outputs = newOutputs
            return self.watcher
        }
        if let watcher { watcher.queue.async { watcher.onChange() } }
    }

    func readiness(of want: String?, input: Bool, ourPID: pid_t) -> DeviceReadiness {
        DeviceReadiness.classify(present: true, hogOwner: -1, ourPID: ourPID)
    }
}

/// A directory store holding one fixed feed as its "bundled" snapshot.
/// Bundled, never synced, so the freshness line reads the same on any
/// day. Writes are dropped.
final class ShotDirectoryStorage: ReflectorDirectoryStoring {
    private let feed: Data

    init(feed: String) { self.feed = Data(feed.utf8) }

    func bundledSnapshot() -> Data? { feed }
    func cachedFeed() -> Data? { nil }
    func writeCachedFeed(_ data: Data) throws {}
    func removeCachedFeed() {}
    func syncMetadata() -> ReflectorSyncMetadata { ReflectorSyncMetadata() }
    func writeSyncMetadata(_ metadata: ReflectorSyncMetadata) throws {}
}

/// A feed fetcher that never connects. It answers with `payload` when a
/// change check has set one, and otherwise fails as if offline.
final class ShotFeedFetcher: ReflectorFeedFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?

    var payload: Data? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    private var count = 0
    /// How many times it has been asked.
    var fetches: Int { lock.withLock { count } }

    func fetch(_ request: ReflectorFeedRequest) async throws -> ReflectorFeedResponse {
        lock.withLock { count += 1 }
        guard let data = payload else { throw URLError(.notConnectedToInternet) }
        return .payload(data: data, etag: nil, lastModified: nil)
    }
}

/// A vocoder listing with a fixed answer, for pictures. It never opens a port.
struct ListedVocoderEnroller: VocoderEnrolling {
    let listed: [VocoderCandidate]
    func candidates() -> [VocoderCandidate] { listed }
    func enrol(serial: String) throws -> VocoderEnrolment {
        VocoderEnrolment(
            result: .notCompiled, serial: serial, port: nil, prodid: nil, model: nil,
            message: "Pictures never open a device.")
    }
}

/// The RadioID database as a shot sees it: counts held in memory, a sync that
/// fails or succeeds on cue, and nothing on disk or on the network.
final class ShotRadioIDStore: RadioIDStoring, @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private let lock = NSLock()
    private var _stats = RadioIDStats.empty
    private var _failure: String?

    var held: RadioIDStats {
        get { lock.withLock { _stats } }
        set { lock.withLock { _stats = newValue } }
    }
    var failure: String? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }

    func stats() throws -> RadioIDStats { held }

    func sync(manual: Bool, intervalSeconds: UInt64) throws -> RadioIDSyncResult {
        if let failure { throw Failure(description: failure) }
        return .unchanged
    }

    func remove() throws { held = .empty }
}
