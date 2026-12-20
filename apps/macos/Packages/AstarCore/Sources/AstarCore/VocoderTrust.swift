// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation
import Observation

// MARK: - Stick kinds

/// Which kind of AMBE vocoder stick a trusted vocoder is.
///
/// The cases are declared in astar's default preference order, the order a
/// list of sticks should be sorted in when nothing else decides: a DVstick 30
/// (AMBE-3000) first, then a xombe stick with an AMBE-3000, then a DVstick 33
/// (AMBE-3003), then a xombe stick with an AMBE-3003. `<` and
/// ``defaultPreferenceRank`` follow that order.
///
/// A record's kind comes from its enrolment PRODID (``TrustedVocoder/kind``),
/// which can tell an AMBE-3000 from an AMBE-3003 but not a DVMEGA stick from
/// a xombe one. The engine's stick list can: its rows name the kind
/// (``VocoderStickRow/kind``, e.g. `dvsi-3000`), which
/// ``init(engineName:)`` reads. This is the one stick-kind type on the Swift
/// side; it mirrors the engine's `StickKind`, rank for rank.
public enum VocoderStickKind: String, Codable, CaseIterable, Comparable, Sendable {
    /// A DVMEGA DVstick 30, or a ThumbDV / DV3000: one AMBE-3000.
    case dvstick30
    /// A xombe stick carrying an AMBE-3000.
    case xombe3000
    /// A DVMEGA DVstick 33: one AMBE-3003, three vocoder channels.
    case dvstick33
    /// A xombe stick carrying an AMBE-3003.
    case xombe3003

    /// The position in astar's default preference order, 0 first.
    public var defaultPreferenceRank: Int {
        Self.allCases.firstIndex(of: self) ?? Self.allCases.count
    }

    /// Whether the chip is an AMBE-3003 (three channels, opened at 921 600
    /// baud and tagged `=AMBE3003` in the engine's trust list).
    public var isAMBE3003: Bool { self == .dvstick33 || self == .xombe3003 }

    /// How many vocoders the stick is.
    public var channels: Int { isAMBE3003 ? 3 : 1 }

    /// Whether this is a xombe stick rather than a DVSI one.
    public var isXombe: Bool { self == .xombe3000 || self == .xombe3003 }

    /// Whether astar can use this kind: every AMBE-3000 and the DVstick 33.
    /// A xombe stick answering as an AMBE-3003 is refused for now. Matches
    /// the engine's `StickKind::supported`.
    public var isSupported: Bool { self != .xombe3003 }

    /// The engine's name for this kind, as the stick list and the candidate
    /// list carry it: `dvsi-3000`, `xombe-3000`, `dvsi-3003`, `xombe-3003`.
    public var engineName: String {
        switch self {
        case .dvstick30: return "dvsi-3000"
        case .xombe3000: return "xombe-3000"
        case .dvstick33: return "dvsi-3003"
        case .xombe3003: return "xombe-3003"
        }
    }

    /// The kind an engine name (``engineName``) stands for; `nil` for any
    /// other string.
    public init?(engineName: String) {
        guard let kind = Self.allCases.first(where: { $0.engineName == engineName }) else {
            return nil
        }
        self = kind
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.defaultPreferenceRank < rhs.defaultPreferenceRank
    }
}

// MARK: - The record

/// One AMBE vocoder stick the operator has added in Settings → Hardware.
///
/// The engine opens a vocoder port only when its USB serial number is on this
/// list. USB identity alone cannot tell a DVstick from a radio's CAT/PTT
/// cable — both enumerate as FTDI FT-X parts — and opening a tty raises
/// DTR/RTS, which on a cable can key a transmitter. So the list is built one
/// stick at a time, by the operator, through enrolment.
///
/// Per-machine hardware, like an audio device's identity: it is stored in
/// this Mac's preferences under `vocoder.trusted` and is never written into an
/// exported `.astarconfig` (see `ConfigArchive`).
public struct TrustedVocoder: Codable, Equatable, Identifiable, Sendable {
    /// The USB serial number — the identity trust is recorded against.
    public var serial: String
    /// PRODID as the chip reported it at enrolment (e.g. `AMBE3000R`).
    public var prodid: String?
    /// Model label from enrolment (e.g. "DVstick 30 / ThumbDV-class").
    public var model: String?
    /// When this Mac last saw the stick attached. `nil` until it has been.
    public var lastSeen: Date?

    public var id: String { serial }

    /// The tag the engine's trust list carries after a DVstick 33's serial.
    public static let ambe3003Tag = "AMBE3003"

    /// Whether enrolment read an `AMBE3003*` PRODID: a DVstick 33, which the
    /// engine drives as three vocoder channels.
    public var isAMBE3003: Bool { prodid?.hasPrefix(Self.ambe3003Tag) ?? false }

    /// This stick's entry in the engine's trust list: the bare serial for an
    /// AMBE-3000, `SERIAL=AMBE3003` for a DVstick 33. Only a tagged serial is
    /// opened as an AMBE-3003 (921 600 baud, RTS/CTS after its handshake);
    /// the tag never widens the list.
    public var trustEntry: String { isAMBE3003 ? "\(serial)=\(Self.ambe3003Tag)" : serial }

    /// What kind of stick this is, from its enrolment PRODID: a DVstick 33
    /// for `AMBE3003*`, a DVstick 30 (AMBE-3000) otherwise.
    public var kind: VocoderStickKind { isAMBE3003 ? .dvstick33 : .dvstick30 }

    /// How many vocoders this stick is: three for a DVstick 33, one otherwise.
    public var channels: Int { kind.channels }

    /// "3 channels" for a DVstick 33, shown beside its name; `nil` for a
    /// single-channel stick, which needs no such note.
    public var channelSummary: String? { channels > 1 ? "\(channels) channels" : nil }

    /// The name Settings shows: the enrolment's model label, or — for a
    /// record without one — the DVstick 33's own name when its PRODID says so.
    public var displayName: String {
        model ?? (isAMBE3003 ? "DVstick 33 / AMBE-3003" : "AMBE vocoder")
    }

    public init(serial: String, prodid: String?, model: String?, lastSeen: Date?) {
        self.serial = serial
        self.prodid = prodid
        self.model = model
        self.lastSeen = lastSeen
    }

    /// Whether `serial` is one the engine can be handed safely.
    ///
    /// The FFI reads the list as comma-, whitespace- or newline-separated, so
    /// a "serial" carrying any of those would arrive as two serials — a way
    /// for a hand-edited preferences domain to widen the list. Real FTDI
    /// serials are short printable ASCII; anything else is refused. `=` is
    /// refused too: the engine reads `SERIAL=AMBE3003` as a tag, which only
    /// ``trustEntry`` may add, from the enrolment's PRODID.
    public static func isAcceptable(serial: String) -> Bool {
        guard !serial.isEmpty, serial.count <= 64 else { return false }
        return serial.unicodeScalars.allSatisfy { s in
            s.isASCII && s.value > 0x20 && s.value < 0x7F && s != "," && s != "="
        }
    }

    /// Drop unacceptable serials and duplicates, keeping the first of each.
    static func sanitized(_ list: [TrustedVocoder]) -> [TrustedVocoder] {
        var seen = Set<String>()
        var out = [TrustedVocoder]()
        for var v in list {
            v.serial = v.serial.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isAcceptable(serial: v.serial), seen.insert(v.serial).inserted else { continue }
            out.append(v)
        }
        return out
    }
}

// MARK: - Storage

/// Where the trust list lives. A protocol so the view-model is testable
/// without a preferences domain.
public protocol VocoderTrustStore: AnyObject {
    func load() -> [TrustedVocoder]
    func save(_ vocoders: [TrustedVocoder])
}

/// The trust list as JSON under `vocoder.trusted`.
///
/// JSON `Data`, not a plist array: `ConfigArchive` exports only scalars, so
/// even a future prefix change could not carry this key into a file. The key
/// is excluded by name as well (see `ConfigArchive.machineLocalPrefixes`).
public final class UserDefaultsVocoderTrustStore: VocoderTrustStore {
    public static let key = "vocoder.trusted"
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = ProcessStorage.defaults) {
        self.defaults = defaults
    }

    /// Anything unreadable reads as nothing trusted — the only safe direction.
    public func load() -> [TrustedVocoder] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let list = try? decoder.decode([TrustedVocoder].self, from: data) else { return [] }
        return TrustedVocoder.sanitized(list)
    }

    public func save(_ vocoders: [TrustedVocoder]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(vocoders) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// The serials alone.
    public func serials() -> [String] { load().map(\.serial) }

    /// The engine's trust list, for the station config at launch: one
    /// ``TrustedVocoder/trustEntry`` per stick.
    public func trustEntries() -> [String] { load().map(\.trustEntry) }
}

// MARK: - D-Star vocoder choice

/// Where D-Star's vocoder choice lives: `vocoder.dstar` in this Mac's
/// preferences, `"dongle"`, `"software"` or `"vocals"` (the engine's own
/// spelling; `"vocals"` is real only in a build made with vocals).
///
/// Machine-local, like the trust list: the whole `vocoder.` prefix is kept out
/// of exported configs (`ConfigArchive.machineLocalPrefixes`), which is right
/// here too — whether the software vocoder exists depends on the build, not
/// on the operator. Anything absent or unreadable reads as the dongle, the
/// default.
public enum DStarVocoderPreference {
    public static let key = "vocoder.dstar"

    public static func load(_ defaults: UserDefaults = ProcessStorage.defaults) -> DStarVocoder {
        defaults.string(forKey: key).flatMap(DStarVocoder.init(rawValue:)) ?? .dongle
    }

    public static func save(
        _ vocoder: DStarVocoder, _ defaults: UserDefaults = ProcessStorage.defaults
    ) {
        defaults.set(vocoder.rawValue, forKey: key)
    }
}

/// Where P25's vocoder choice lives: `vocoder.p25`, `"op25"` or `"vocals"`.
/// Machine-local like `vocoder.dstar` (the `vocoder.` prefix is never
/// exported), and absent or unreadable reads as OP25, the default.
public enum P25VocoderPreference {
    public static let key = "vocoder.p25"

    public static func load(_ defaults: UserDefaults = ProcessStorage.defaults) -> P25Vocoder {
        defaults.string(forKey: key).flatMap(P25Vocoder.init(rawValue:)) ?? .op25
    }

    public static func save(
        _ vocoder: P25Vocoder, _ defaults: UserDefaults = ProcessStorage.defaults
    ) {
        defaults.set(vocoder.rawValue, forKey: key)
    }
}

/// Where M17's Codec 2 choice lives: `vocoder.m17`, `"astar"` or `"codec2"`.
/// Machine-local like the other `vocoder.` keys (whether the reference can be
/// opened depends on this Mac), and absent or unreadable reads as astar's own,
/// the default.
public enum M17VocoderPreference {
    public static let key = "vocoder.m17"

    public static func load(_ defaults: UserDefaults = ProcessStorage.defaults) -> M17Vocoder {
        defaults.string(forKey: key).flatMap(M17Vocoder.init(rawValue:)) ?? .astar
    }

    public static func save(
        _ vocoder: M17Vocoder, _ defaults: UserDefaults = ProcessStorage.defaults
    ) {
        defaults.set(vocoder.rawValue, forKey: key)
    }
}

/// The modes Settings → Vocoders lists, and what each may use. Pure, so the
/// rule — a software vocoder for D-Star only — is pinned by tests rather than
/// buried in a view.
public enum VocoderModeRow: String, CaseIterable, Identifiable, Sendable {
    case dstar, ysf, nxdn, dmr

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dstar: return "D-Star"
        case .ysf: return "System Fusion"
        case .nxdn: return "NXDN"
        case .dmr: return "DMR"
        }
    }

    /// Only D-Star's AMBE 3600×2400 is out of patent, so only D-Star may
    /// offer the software vocoder.
    public var allowsSoftwareVocoder: Bool { self == .dstar }

    /// The picker label for the experimental vocoder, D-Star and P25 alike.
    public static let vocalsLabel = "vocals (Gregg Wonderly, experimental)"
    /// P25's default choice, in the picker a vocals build shows.
    public static let p25Op25Label = "OP25 IMBE (default)"
    /// M17's picker, which has no software/dongle split: two Codec 2s.
    public static let m17Title = "M17"
    public static let m17AstarLabel = "astar Codec 2 (default)"
    public static let m17ReferenceLabel = "Codec 2 reference (LGPL)"
    /// Why the reference is greyed out. Lower-case start: it is spliced into a
    /// sentence, and capitalised when it stands alone.
    public static let m17ReferenceMissing =
        "the Codec 2 reference library isn’t available in this build or on this Mac."
    public static let m17Caption =
        "Both sound the same on the air; astar’s own needs nothing installed."
    /// The caption under a chosen vocals vocoder.
    public static let vocalsCaption =
        "vocals is experimental and is not bit-exact with a DVSI chip."

    /// Why a mode is dongle-only, shown beside it.
    public static let ambePlus2Reason =
        "Dongle only. These modes use AMBE+2, which is covered by US patent "
        + "8,359,197 until 2028-05-20, so astar has no software vocoder for them."

    /// Why Software is greyed out in a build without it.
    public static let softwareNotInBuild =
        "This build of astar doesn’t include the software vocoder."

    // P25 is not a case: it has no choice to make. P25 Phase 1 is IMBE, which
    // no DVSI stick astar supports can decode, so its row only states what it
    // uses and why — and the cases above stay the modes a stick can serve.

    /// The P25 row's title.
    public static let p25Title = "P25"
    /// What P25 uses, shown where the other rows show a picker or "Dongle only".
    public static let p25Software = "Software (IMBE)"
    /// The P25 row's label in a build without P25.
    public static let p25NotInBuildLabel = "Not in this build"
    /// The P25 caption in a build without P25.
    public static let p25NotInBuild =
        "This build of astar doesn’t include P25, so P25 reflectors are listed but "
        + "can’t be dialled."
}

// MARK: - Stick choice

/// Which trusted stick astar tries first: `vocoder.stick` in this Mac's
/// preferences, `"auto"` (Automatic, the default) or a stick's USB serial.
///
/// Machine-local like the trust list it picks from: the `vocoder.` prefix
/// keeps it out of exported configs (`ConfigArchive.machineLocalPrefixes`),
/// and an import cannot write it.
public enum StickChoiceSettings {
    public static let key = "vocoder.stick"
    public static let automatic = "auto"

    /// Anything absent or unreadable reads as Automatic.
    public static func load(_ defaults: UserDefaults) -> String {
        guard let raw = defaults.string(forKey: key) else { return automatic }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return automatic }
        if value == automatic { return automatic }
        return TrustedVocoder.isAcceptable(serial: value) ? value : automatic
    }

    public static func save(_ choice: String, _ defaults: UserDefaults) {
        defaults.set(choice, forKey: key)
    }

    /// serial → PRODID for every trusted stick whose chip is known.
    public static func chips(from trusted: [TrustedVocoder]) -> [String: String] {
        var out = [String: String]()
        for v in trusted {
            if let prodid = v.prodid, !prodid.isEmpty { out[v.serial] = prodid }
        }
        return out
    }
}

// MARK: - Engine seam

/// The two engine calls Settings → Hardware makes. A protocol so tests run
/// against a fake: **the real `enrol` opens a serial port.**
public protocol VocoderEnrolling: Sendable {
    /// Vocoder-class USB ports by serial. Enumeration only; opens nothing.
    func candidates() -> [VocoderCandidate]
    /// Open the port, drive DTR/RTS low, ask for PRODID, close, classify.
    /// Blocks up to about four seconds. Only ever from a person's click, or
    /// for the one stick ``VocoderAutoTrust/qualifies(_:)`` (a xombe stick on
    /// its own USB port, which has no radio-key line) from
    /// ``VocoderSettings/adoptAutoTrustableSticks()``.
    func enrol(serial: String) throws -> VocoderEnrolment
}

/// The engine itself, through the AstarStation binding.
public struct LiveVocoderEnroller: VocoderEnrolling {
    public init() {}
    public func candidates() -> [VocoderCandidate] { Station.listVocoderCandidates() }
    public func enrol(serial: String) throws -> VocoderEnrolment {
        try Station.enrolVocoder(serial: serial)
    }
}

// MARK: - Auto-trust and dismissed sticks

/// Which attached stick astar may enrol without a click.
///
/// Opening an FTDI tty raises DTR/RTS, which can key a radio, so only the
/// xombe stick's own USB serial port (a CDC device, `2e8a:0009`) qualifies.
/// Everything else waits for a person.
public enum VocoderAutoTrust {
    public static let xombeUSBID = "2e8a:0009"

    public static func qualifies(_ c: VocoderCandidate) -> Bool {
        c.kind == "xombe" && c.usbID == xombeUSBID
    }
}

/// Serials of sticks the operator removed. An auto-trustable stick on this
/// list needs a click again. Machine-local (`vocoder.` is never exported).
public enum DismissedSticks {
    public static let key = "vocoder.dismissed"

    public static func load(_ d: UserDefaults) -> Set<String> {
        Set(d.stringArray(forKey: key) ?? [])
    }

    public static func save(_ s: Set<String>, _ d: UserDefaults) {
        d.set(s.sorted(), forKey: key)
    }
}

// MARK: - View-model

/// Settings → Hardware and Vocoders: the trusted sticks, what is attached now, and the
/// add/remove actions.
///
/// Listing is cheap and opens nothing, so `refresh()` may run whenever the
/// pane appears. Enrolment is the one call that opens a port that is not yet
/// trusted; it runs from `enrol(_:)`, which the UI calls only after the
/// operator has confirmed the CAT-cable warning, or, for a stick
/// ``VocoderAutoTrust/qualifies(_:)``, from `adoptAutoTrustableSticks()`.
/// `refresh()` never enrols.
@MainActor
@Observable
public final class VocoderSettings {
    public private(set) var trusted: [TrustedVocoder]
    /// Every vocoder-class port attached at the last `refresh()`.
    public private(set) var candidates: [VocoderCandidate] = []
    /// The serial being enrolled right now, if any. One at a time.
    public private(set) var enrollingSerial: String?
    /// Serials the operator removed; an auto-trustable one needs a click again.
    public private(set) var dismissed: Set<String>
    /// The last enrolment outcome per serial, manual or automatic.
    public private(set) var outcomes: [String: VocoderEnrolment] = [:]
    /// Serials already tried automatically while plugged in.
    private var autoTried: Set<String> = []

    private let store: VocoderTrustStore
    private let enroller: VocoderEnrolling
    private let now: () -> Date
    private let onTrustChanged: ([String]) -> Void

    /// Which trusted stick is tried first: `"auto"` or a serial.
    public private(set) var stickChoice: String
    /// The engine's last stick list; `nil` until `refreshStickReport()` has
    /// heard from it.
    public private(set) var stickReport: VocoderStickReport?
    private let onStickChoiceChanged: (String, [String: String]) -> Void
    private let stickReporter: () -> VocoderStickReport?

    /// D-Star's vocoder: the dongle unless the operator chose software.
    public private(set) var dstarVocoder: DStarVocoder
    /// Whether this build contains the software D-Star vocoder. When it does
    /// not, Software is offered greyed out with the reason.
    public let softwareVocoderCompiled: Bool
    /// Whether this build contains P25 (and with it the IMBE vocoder). The
    /// P25 row says "Software (IMBE)" when it does, "Not in this build" when
    /// it does not.
    public let p25Compiled: Bool
    /// Whether this build contains the experimental vocals vocoder. When it
    /// does not, the pane is exactly the plain one: no extra D-Star option and
    /// P25's fixed row.
    public let vocalsCompiled: Bool
    /// P25's vocoder: OP25's IMBE unless the operator chose vocals.
    public private(set) var p25Vocoder: P25Vocoder
    /// M17's Codec 2: astar's own unless the operator chose the reference.
    public private(set) var m17Vocoder: M17Vocoder
    /// Whether the Codec 2 reference can be opened on this Mac right now.
    /// When it cannot, that option is offered greyed out with the reason.
    public let m17ReferenceAvailable: Bool
    private let onM17VocoderChanged: (M17Vocoder) -> Void
    private let dstarDefaults: UserDefaults
    private let onDStarVocoderChanged: (DStarVocoder) -> Void
    private let onP25VocoderChanged: (P25Vocoder) -> Void

    public init(
        store: VocoderTrustStore = UserDefaultsVocoderTrustStore(),
        enroller: VocoderEnrolling = LiveVocoderEnroller(),
        now: @escaping () -> Date = Date.init,
        onTrustChanged: @escaping ([String]) -> Void = { _ in },
        dstarDefaults: UserDefaults = ProcessStorage.defaults,
        softwareVocoderCompiled: Bool = Station.dstarSoftwareVocoderCompiled,
        p25Compiled: Bool = Station.p25Compiled,
        onDStarVocoderChanged: @escaping (DStarVocoder) -> Void = { _ in },
        vocalsCompiled: Bool = Station.vocalsCompiled,
        onP25VocoderChanged: @escaping (P25Vocoder) -> Void = { _ in },
        onStickChoiceChanged: @escaping (String, [String: String]) -> Void = { _, _ in },
        m17ReferenceAvailable: Bool = Station.m17ReferenceCodec2Available,
        onM17VocoderChanged: @escaping (M17Vocoder) -> Void = { _ in },
        stickReporter: @escaping () -> VocoderStickReport? = { nil }
    ) {
        self.store = store
        self.enroller = enroller
        self.now = now
        self.onTrustChanged = onTrustChanged
        self.trusted = TrustedVocoder.sanitized(store.load())
        self.dstarDefaults = dstarDefaults
        self.softwareVocoderCompiled = softwareVocoderCompiled
        self.p25Compiled = p25Compiled
        self.onDStarVocoderChanged = onDStarVocoderChanged
        self.dstarVocoder = DStarVocoderPreference.load(dstarDefaults)
        self.vocalsCompiled = vocalsCompiled
        self.onP25VocoderChanged = onP25VocoderChanged
        self.p25Vocoder = P25VocoderPreference.load(dstarDefaults)
        self.m17ReferenceAvailable = m17ReferenceAvailable
        self.onM17VocoderChanged = onM17VocoderChanged
        self.m17Vocoder = M17VocoderPreference.load(dstarDefaults)
        self.onStickChoiceChanged = onStickChoiceChanged
        self.stickReporter = stickReporter
        self.stickChoice = StickChoiceSettings.load(dstarDefaults)
        self.dismissed = DismissedSticks.load(dstarDefaults)
    }

    /// Choose the stick astar tries first; `nil` is Automatic. Saves it,
    /// tells the engine with each trusted stick's PRODID, and re-reads the
    /// engine's stick list.
    public func chooseStick(_ serial: String?) {
        let choice = serial.flatMap { serials.contains($0) ? $0 : nil } ?? StickChoiceSettings.automatic
        stickChoice = choice
        StickChoiceSettings.save(choice, dstarDefaults)
        onStickChoiceChanged(choice, StickChoiceSettings.chips(from: trusted))
        refreshStickReport()
    }

    /// Ask the engine for its stick list. Opens nothing.
    public func refreshStickReport() {
        stickReport = stickReporter()
    }

    /// What D-Star's picker offers: vocals only in a build that has it.
    public var dstarOptions: [DStarVocoder] {
        vocalsCompiled ? [.dongle, .software, .vocals] : [.dongle, .software]
    }

    /// P25 is a picker only in a build with vocals; otherwise a fixed row.
    public var p25ShowsPicker: Bool { vocalsCompiled && p25Compiled }
    public var p25Options: [P25Vocoder] { [.op25, .vocals] }

    /// Vocals is stored for D-Star, but this build cannot honour it (a
    /// preference written by a build that had it). The picker keeps showing it,
    /// unavailable; D-Star refuses to connect (the engine's VOCALS_NOT_COMPILED_DSTAR)
    /// until the operator chooses another vocoder, and the caption says so.
    public var vocalsChosenButMissing: Bool {
        dstarVocoder == .vocals && !vocalsCompiled
    }

    /// Vocals is stored for P25, but this build cannot honour it (a preference
    /// written by a build that had it). The fixed P25 row has no picker, so the
    /// pane offers a button that sets the choice back to OP25.
    public var p25ChosenButMissing: Bool {
        p25Vocoder == .vocals && !vocalsCompiled
    }

    /// Choose P25's vocoder. Vocals is refused in a build without it.
    public func setP25Vocoder(_ vocoder: P25Vocoder) {
        guard vocoder != p25Vocoder else { return }
        if vocoder == .vocals && !vocalsCompiled { return }
        p25Vocoder = vocoder
        P25VocoderPreference.save(vocoder, dstarDefaults)
        onP25VocoderChanged(vocoder)
    }

    /// The reference is stored for M17, but it cannot be opened here (a
    /// preference written on another Mac, or before libcodec2 went away). The
    /// picker keeps showing it, unavailable; M17 refuses to connect until the
    /// operator chooses astar's own, and the pane says so.
    public var m17ChosenButMissing: Bool {
        m17Vocoder == .codec2 && !m17ReferenceAvailable
    }

    /// Choose M17's Codec 2. The reference is refused where it cannot be
    /// opened, so the picker never stores a choice that cannot work.
    public func setM17Vocoder(_ vocoder: M17Vocoder) {
        guard vocoder != m17Vocoder else { return }
        if vocoder == .codec2 && !m17ReferenceAvailable { return }
        m17Vocoder = vocoder
        M17VocoderPreference.save(vocoder, dstarDefaults)
        onM17VocoderChanged(vocoder)
    }

    /// The software choice is stored, but this build cannot honour it (a
    /// preference written by a build that had it). D-Star connects will be
    /// refused until the operator picks the dongle; the pane says so.
    public var softwareChosenButMissing: Bool {
        dstarVocoder == .software && !softwareVocoderCompiled
    }

    /// Choose D-Star's vocoder. Software is refused in a build without it, so
    /// the picker can never store a choice that cannot work.
    public func setDStarVocoder(_ vocoder: DStarVocoder) {
        guard vocoder != dstarVocoder else { return }
        if vocoder == .software && !softwareVocoderCompiled { return }
        if vocoder == .vocals && !vocalsCompiled { return }
        dstarVocoder = vocoder
        DStarVocoderPreference.save(vocoder, dstarDefaults)
        onDStarVocoderChanged(vocoder)
    }

    /// The serials, in the order they were added.
    public var serials: [String] { trusted.map(\.serial) }

    /// The engine's trust list: what `onTrustChanged` is handed.
    public var trustEntries: [String] { trusted.map(\.trustEntry) }

    /// Attached ports not yet trusted — what "Add vocoder…" offers.
    public var addableCandidates: [VocoderCandidate] {
        let known = Set(serials)
        return candidates.filter { !known.contains($0.serial) }
    }

    /// A stick on the trusted list is plugged in now, as of the last
    /// `refresh()`. Settings → Vocoders lights its dongle-only rows with it.
    public var trustedStickConnected: Bool {
        let known = Set(trusted.map(\.serial))
        return candidates.contains { known.contains($0.serial) }
    }

    /// Nothing trusted, but something vocoder-shaped is plugged in: the case
    /// an upgrade from a scanning build lands in. Drives a gentle hint.
    public var suggestsAdding: Bool { trusted.isEmpty && !candidates.isEmpty }

    public func isConnected(serial: String) -> Bool {
        candidates.contains { $0.serial == serial }
    }

    public func port(serial: String) -> String? {
        candidates.first { $0.serial == serial }?.port
    }

    /// Re-list attached ports and stamp "last seen" on trusted sticks that
    /// are present. Opens nothing.
    public func refresh() {
        let listed = enroller.candidates()
        if listed != candidates { candidates = listed }
        let present = Set(listed.map(\.serial))
        autoTried.formIntersection(present)
        guard trusted.contains(where: { present.contains($0.serial) }) else { return }
        let stamp = now()
        trusted = trusted.map { v in
            var v = v
            if present.contains(v.serial) { v.lastSeen = stamp }
            return v
        }
        store.save(trusted)
    }

    /// Whether a person must click before this stick is enrolled.
    public func needsConfirmation(_ c: VocoderCandidate) -> Bool {
        !VocoderAutoTrust.qualifies(c) || dismissed.contains(c.serial)
    }

    /// Enrol, one at a time, each detected stick that needs no confirmation
    /// and has not been tried since it was plugged in. Never called from
    /// `refresh()`.
    @discardableResult
    public func adoptAutoTrustableSticks() async -> [VocoderEnrolment] {
        guard enrollingSerial == nil else { return [] }
        var results: [VocoderEnrolment] = []
        for c in addableCandidates where !needsConfirmation(c) && !autoTried.contains(c.serial) {
            // A serial shared by two devices could open the other one.
            guard candidates.filter({ $0.serial == c.serial }).count == 1 else { continue }
            autoTried.insert(c.serial)
            if let outcome = await enrol(c) { results.append(outcome) }
        }
        return results
    }

    /// Enrol `candidate`. Returns the engine's outcome, or `nil` when another
    /// enrolment is already running. Trusts the stick only on `.trusted`.
    @discardableResult
    public func enrol(_ candidate: VocoderCandidate) async -> VocoderEnrolment? {
        guard enrollingSerial == nil else { return nil }
        guard TrustedVocoder.isAcceptable(serial: candidate.serial) else {
            return VocoderEnrolment(
                result: .notFound, serial: candidate.serial, port: candidate.port, prodid: nil,
                model: nil, message: "That device has no usable USB serial number.")
        }
        enrollingSerial = candidate.serial
        defer { enrollingSerial = nil }
        let enroller = self.enroller
        let serial = candidate.serial
        let outcome: VocoderEnrolment
        do {
            outcome = try await Task.detached(priority: .userInitiated) {
                try enroller.enrol(serial: serial)
            }.value
        } catch {
            outcome = VocoderEnrolment(
                result: .openFailed, serial: serial, port: candidate.port, prodid: nil,
                model: nil, message: "Enrolment failed. Nothing was added.")
        }
        outcomes[serial] = outcome
        if outcome.isTrusted, dismissed.remove(serial) != nil {
            DismissedSticks.save(dismissed, dstarDefaults)
        }
        if outcome.isTrusted, !serials.contains(serial) {
            trusted.append(
                TrustedVocoder(
                    serial: serial, prodid: outcome.prodid, model: outcome.model,
                    lastSeen: now()))
            store.save(trusted)
            onTrustChanged(trustEntries)
        }
        return outcome
    }

    /// Stop trusting `serial`. The engine will not open it again.
    public func remove(serial: String) {
        let before = trusted.count
        dismissed.insert(serial)
        DismissedSticks.save(dismissed, dstarDefaults)
        outcomes[serial] = nil
        trusted.removeAll { $0.serial == serial }
        guard trusted.count != before else { return }
        store.save(trusted)
        onTrustChanged(trustEntries)
        // The stick that was chosen is gone: back to Automatic, told to the
        // engine explicitly (a trust change keeps the old choice).
        if stickChoice == serial { chooseStick(nil) } else { refreshStickReport() }
    }
}

// MARK: - Presentation

/// A headline, detail and symbol for an enrolment outcome. Pure, so the
/// wording is pinned by tests rather than buried in a view.
public struct VocoderOutcomeSummary: Equatable {
    public let title: String
    public let detail: String
    public let systemImage: String
    public let isSuccess: Bool
    /// A line under the detail for a multi-channel stick (a DVstick 33);
    /// `nil` for every other outcome.
    public let channelNote: String?

    public init(_ outcome: VocoderEnrolment) {
        detail = outcome.message
        isSuccess = outcome.isTrusted
        let is3003 = outcome.prodid?.hasPrefix(TrustedVocoder.ambe3003Tag) ?? false
        channelNote =
            outcome.result == .trusted && is3003
            ? "It has three vocoder channels. A call uses one of them."
            : nil
        switch outcome.result {
        case .trusted:
            title = is3003 ? "DVstick 33 added" : "Vocoder added"
            systemImage = "checkmark.circle.fill"
        case .unsupported:
            title = "This vocoder chip isn’t supported"
            systemImage = "xmark.octagon"
        case .wrongDevice:
            title = "Not a supported vocoder"
            systemImage = "xmark.octagon"
        case .noAnswer:
            title = "Not a vocoder"
            systemImage = "exclamationmark.triangle.fill"
        case .openFailed:
            title = "Couldn’t open the device"
            systemImage = "exclamationmark.triangle.fill"
        case .notFound:
            title = "Device not found"
            systemImage = "questionmark.circle"
        case .notCompiled:
            title = "No vocoder support"
            systemImage = "xmark.octagon"
        }
    }
}

/// Whether a connect failure should carry an "Open Settings → Hardware"
/// button: true exactly when the failure is the engine's (or the session's)
/// "no trusted vocoder" refusal.
public enum VocoderSetupPrompt {
    public static func offersSettings(for message: String?) -> Bool {
        guard let message else { return false }
        return message.localizedCaseInsensitiveContains("No trusted vocoder")
    }

    /// D-Star's "no trusted vocoder" refusal in a build with the software
    /// vocoder: the shared sentence, plus the other way to get D-Star going.
    /// The same words as the engine's `NO_TRUSTED_VOCODER_DSTAR`.
    public static let dstarNoTrustedVocoderMessage =
        Station.noTrustedVocoderMessage
        + ", or switch D-Star to the software vocoder in Settings → Vocoders"

    /// Whether a connect failure should also carry "Use the Software Vocoder
    /// for D-Star": true exactly for D-Star's own no-trusted-vocoder refusal,
    /// which only a build with the software vocoder produces.
    public static func offersSoftwareSwitch(for message: String?) -> Bool {
        guard let message else { return false }
        return message.localizedCaseInsensitiveContains("switch D-Star to the software vocoder")
    }

    /// The refusal for `network` when nothing is trusted. D-Star names the
    /// software vocoder when this build has it; the AMBE+2 networks never do.
    public static func noTrustedVocoderMessage(
        for network: Network, softwareCompiled: Bool = Station.dstarSoftwareVocoderCompiled
    ) -> String {
        if network == .dstar && softwareCompiled {
            return dstarNoTrustedVocoderMessage + "."
        }
        return Station.noTrustedVocoderMessage + "."
    }
}
