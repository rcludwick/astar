// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Every object the app's views read from the environment, in one place.
///
/// The Mac window, the picture renderer, the previews and the iPhone app all
/// hand their views the same objects. Listing them in each place let one
/// platform forget an object, and a view that reads an object nobody injected
/// stops the app the moment it appears. With one list, adding an object means
/// adding a property here, and every place that builds an `AppObjects` stops
/// compiling until it supplies it.
@MainActor
public final class AppObjects {
    public let session: CallSession
    public let reflectors: ReflectorDirectory
    public let dmrTalkgroups: DmrTalkgroupDirectory
    public let allstar: AllStarDirectory
    public let bluetooth: BluetoothPTTController
    public let remoteKeys: RemoteKeysController
    public let dialer: Dialer
    public let setups: SetupController
    public let micAnalyzer: MicAnalyzerController
    public let deviceMonitor: AudioDeviceMonitor
    public let navigation: AppNavigation
    public let vocoders: VocoderSettings
    public let radioID: RadioIDSync
    public let wizard: SetupWizardModel
    #if os(macOS)
        /// USB radio interfaces are a Mac thing; phones have none.
        public let serial: SerialController
        /// Whether a newer astar is out. The App Store tells a phone's owner.
        public let updates: UpdateChecker
    #endif

    #if os(macOS)
        public init(
            session: CallSession, reflectors: ReflectorDirectory,
            dmrTalkgroups: DmrTalkgroupDirectory, allstar: AllStarDirectory,
            bluetooth: BluetoothPTTController, remoteKeys: RemoteKeysController,
            dialer: Dialer, setups: SetupController, micAnalyzer: MicAnalyzerController,
            deviceMonitor: AudioDeviceMonitor, navigation: AppNavigation,
            vocoders: VocoderSettings, radioID: RadioIDSync, wizard: SetupWizardModel,
            serial: SerialController, updates: UpdateChecker
        ) {
            self.session = session
            self.reflectors = reflectors
            self.dmrTalkgroups = dmrTalkgroups
            self.allstar = allstar
            self.bluetooth = bluetooth
            self.remoteKeys = remoteKeys
            self.dialer = dialer
            self.setups = setups
            self.micAnalyzer = micAnalyzer
            self.deviceMonitor = deviceMonitor
            self.navigation = navigation
            self.vocoders = vocoders
            self.radioID = radioID
            self.wizard = wizard
            self.serial = serial
            self.updates = updates
        }
    #else
        public init(
            session: CallSession, reflectors: ReflectorDirectory,
            dmrTalkgroups: DmrTalkgroupDirectory, allstar: AllStarDirectory,
            bluetooth: BluetoothPTTController, remoteKeys: RemoteKeysController,
            dialer: Dialer, setups: SetupController, micAnalyzer: MicAnalyzerController,
            deviceMonitor: AudioDeviceMonitor, navigation: AppNavigation,
            vocoders: VocoderSettings, radioID: RadioIDSync, wizard: SetupWizardModel
        ) {
            self.session = session
            self.reflectors = reflectors
            self.dmrTalkgroups = dmrTalkgroups
            self.allstar = allstar
            self.bluetooth = bluetooth
            self.remoteKeys = remoteKeys
            self.dialer = dialer
            self.setups = setups
            self.micAnalyzer = micAnalyzer
            self.deviceMonitor = deviceMonitor
            self.navigation = navigation
            self.vocoders = vocoders
            self.radioID = radioID
            self.wizard = wizard
        }
    #endif
}

extension View {
    /// Hands the view every object in `objects`, in the order the Mac window
    /// has always injected them.
    @MainActor
    public func appObjects(_ objects: AppObjects) -> some View {
        let base = environment(objects.session)
            .environment(objects.reflectors)
            .environment(objects.dmrTalkgroups)
            .environment(objects.allstar)
        #if os(macOS)
            let withMacOnly = base.environment(objects.serial).environment(objects.updates)
        #else
            let withMacOnly = base
        #endif
        return
            withMacOnly
            .environment(objects.bluetooth)
            .environment(objects.remoteKeys)
            .environment(objects.setups)
            .environment(objects.micAnalyzer)
            .environment(objects.deviceMonitor)
            .environment(objects.navigation)
            .environment(objects.vocoders)
            .environment(objects.radioID)
            .environment(objects.dialer)
            .environment(objects.wizard)
    }
}

#if os(iOS)
    extension AppObjects {
        /// The iPhone app's live objects, built the way the Mac's `AppDelegate`
        /// builds them, except: no serial, the audio monitor reads the phone's
        /// one route, the remote keys have no reader, and Bluetooth is asked
        /// for only once a button is chosen.
        public static func phone() -> AppObjects {
            // The simulator's dev login reads these, and every build clears
            // them, so nothing below this line (a child process, a crash
            // report) can see the password.
            let devLogin = SimulatorDevLogin.take()
            let session = CallSession.live(
                store: devLogin.accountStore(), audioSession: PhoneCallAudioSession(),
                // The engine carries the sender, but the phone has no control
                // that reaches it: keep the engine's own gate shut here too.
                pictureSendingCompiled: PlatformCapabilities.pictureSendingCompiled)
            devLogin.dialOnce(on: session)
            let dialer = Dialer(session: session)
            let reflectors = ReflectorDirectory(storage: FileReflectorDirectoryStorage())
            let allstar = AllStarDirectory(
                storage: FileReflectorDirectoryStorage(
                    feedFileName: "allstar.json", metadataFileName: "allstar-sync.json"))
            let dmrTalkgroups = DmrTalkgroupDirectory()
            let radioID = RadioIDSync(
                store: LiveRadioIDStore(), settings: UserDefaultsRadioIDSettingsStore())
            let bluetooth = BluetoothPTTController(centralFactory: { makeCoreBluetoothCentral() })
            let navigation = AppNavigation()
            let setups = SetupController()
            let vocoders = VocoderSettings(
                onTrustChanged: { [weak session] in session?.applyVocoderTrust($0) },
                onDStarVocoderChanged: { [weak session] in session?.applyDStarVocoder($0) },
                onP25VocoderChanged: { [weak session] in session?.applyP25Vocoder($0) },
                onStickChoiceChanged: { [weak session] stick, chips in
                    session?.applyStickChoice(stick: stick, chips: chips)
                },
                onM17VocoderChanged: { [weak session] in session?.applyM17Vocoder($0) },
                stickReporter: { [weak session] in session?.vocoderSticks() })
            let cycler = RepeaterCycler(
                favorites: { session.directoryFavorites() },
                isAvailable: { dialer.isAvailable($0) })
            let remoteKeys = RemoteKeysController(
                session: session, dialer: dialer, cycler: cycler,
                speaker: OutputDeviceSpeaker(outputDeviceUID: { nil }),
                reader: NoRemoteKeysReader(), ticker: DispatchBluetoothPTTTicker(),
                clockMS: BluetoothPTTController.monotonicMS,
                saveOutputGain: { gain in
                    let store = UserDefaultsAudioSettingsStore()
                    var settings = store.load()
                    settings.outputGain = gain
                    store.save(settings)
                })
            let wizard = SetupWizardModel(
                session: session, setups: setups, vocoders: vocoders, bluetooth: bluetooth,
                navigation: navigation, dialer: dialer)

            ConfigVersion.stamp()
            session.reflectorIndex = reflectors.index
            session.allstarIndex = allstar.index
            dmrTalkgroups.onChange = { [weak session] slug, list in
                session?.dmrTalkgroups[slug] = list.talkgroups
                session?.dmrTalkgroupCredits[slug] = list.credit
            }
            setups.attach(session: session, bluetooth: bluetooth)
            return AppObjects(
                session: session, reflectors: reflectors, dmrTalkgroups: dmrTalkgroups,
                allstar: allstar, bluetooth: bluetooth, remoteKeys: remoteKeys, dialer: dialer,
                setups: setups,
                micAnalyzer: MicAnalyzerController(session: session, navigation: navigation),
                deviceMonitor: AudioDeviceMonitor(session: session), navigation: navigation,
                vocoders: vocoders, radioID: radioID, wizard: wizard)
        }
    }
#endif

#if os(iOS)
    /// A way to start the iPhone app already signed in, and already dialling,
    /// for the one script that proves the phone drives the real engine
    /// (`Tools/phone-call.sh`). The environment is read in every build and
    /// cleared in every build; it is acted on only in a Debug build running in
    /// the simulator. A device build, and any Release build, compile the
    /// acting half away.
    struct SimulatorDevLogin {
        var user: String?
        var password: String?
        var node: String?

        /// Read the three variables and remove them from the environment.
        /// Only a Debug simulator build reads them; every other build just
        /// clears them, so a password never reaches memory there.
        static func take() -> SimulatorDevLogin {
            let names = ["ASTAR_DEV_PORTAL_USER", "ASTAR_DEV_PORTAL_PASS", "ASTAR_DEV_DIAL"]
            var taken = SimulatorDevLogin()
            #if DEBUG && targetEnvironment(simulator)
                func value(_ name: String) -> String? {
                    guard let raw = getenv(name) else { return nil }
                    let text = String(cString: raw)
                    return text.isEmpty ? nil : text
                }
                taken = SimulatorDevLogin(
                    user: value(names[0]), password: value(names[1]), node: value(names[2]))
            #endif
            for name in names { unsetenv(name) }
            return taken
        }

        /// Where the session reads its account from. In the simulator with a
        /// dev login, the account goes through the same Keychain item the
        /// Settings field writes, so the app behaves as if it had been typed
        /// in. The simulator's Keychain refuses an unsigned build, and then
        /// the account is held in memory for this run instead. Otherwise it
        /// is the ordinary Keychain store.
        func accountStore() -> CredentialStore {
            #if DEBUG && targetEnvironment(simulator)
                if let user, let password {
                    let account = Credentials(portalUser: user, portalPass: password)
                    let keychain = KeychainCredentialStore()
                    try? keychain.save(account)
                    if keychain.load() == account { return keychain }
                    NSLog("[astar] dev login: Keychain refused it; account held in memory")
                    return InMemoryCredentialStore(account)
                }
            #endif
            return KeychainCredentialStore()
        }

        /// Dial the node once, listen-only: the transmit switch is turned off
        /// before the dial, and nothing here keys or sends audio.
        @MainActor
        func dialOnce(on session: CallSession) {
            #if DEBUG && targetEnvironment(simulator)
                guard let node else { return }
                session.setTxDisabled(true)
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                    do {
                        try session.connect(node: node, network: .allstar)
                    } catch {
                        NSLog("[astar] dev dial failed: %@", error.localizedDescription)
                    }
                }
            #endif
        }
    }
#endif
