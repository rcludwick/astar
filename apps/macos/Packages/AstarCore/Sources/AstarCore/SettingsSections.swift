// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import Observation

/// One collapsible section of the Settings pane, top to bottom.
///
/// Settings grew to fourteen sections, which is several screens of scrolling
/// before you find the one you came for. Each section now folds behind a
/// disclosure triangle, and this enum is the list of them: the title and SF
/// Symbol its header shows, whether it starts open, and the preferences key
/// that remembers whether you left it open.
public enum SettingsSectionID: String, CaseIterable, Hashable, Sendable {
    case savedConfigs
    case micProfiles
    case transmit
    case operatorIdentity = "operator"
    case account
    case echolink
    case dmr
    case nxdn
    case radioid
    case hardware
    case vocoders
    case favorites
    case reflectorDirectory
    case spectrum
    case recording
    case sstv
    case updates
    case backup

    /// The sections this platform's Settings has, in the same order.
    public static let shown = allCases.filter {
        $0 != .updates || PlatformCapabilities.updateNotice
    }

    /// The header text. These are the names the sections already had.
    public var title: String {
        switch self {
        case .operatorIdentity: return "Operator"
        case .account: return "AllStarLink"
        case .echolink: return "EchoLink"
        case .dmr: return "DMR"
        case .nxdn: return "NXDN"
        case .radioid: return "RadioID database"
        case .hardware: return "Hardware"
        case .vocoders: return "Vocoders"
        case .savedConfigs: return "Audio configs"
        case .favorites: return "Favorites"
        case .micProfiles: return "Mic Profiles"
        case .transmit: return TransmitTimeoutPresentation.sectionTitle
        case .reflectorDirectory: return "Reflector directory"
        case .spectrum: return "Spectrum"
        case .recording: return "Recording"
        case .sstv: return "SSTV"
        case .updates: return "Updates"
        case .backup: return "Backup"
        }
    }

    /// The icon beside the title.
    public var icon: AstarIcon {
        switch self {
        case .operatorIdentity: return .profile
        case .account: return .key
        case .echolink: return .radioWaves
        case .dmr: return .dmrSettings
        case .nxdn: return .nxdnSettings
        case .radioid: return .idCard
        case .hardware: return .cpu
        case .vocoders: return .memoryChip
        case .savedConfigs: return .stack
        case .favorites: return .star
        case .micProfiles: return .microphone
        case .transmit: return .timer
        case .reflectorDirectory: return .directory
        case .spectrum: return .waveform
        case .recording: return .record
        case .sstv: return .pictures
        case .updates: return .refresh
        case .backup: return .backup
        }
    }

    /// Who you are starts open; everything you own starts folded, so a fresh
    /// Settings pane fits on about one screen.
    public var defaultExpanded: Bool {
        switch self {
        case .operatorIdentity, .account: return true
        default: return false
        }
    }

    /// Where the open/closed state is remembered. Under `ui.settings.`, which
    /// an exported config never carries (`ConfigArchive.localOnlyPrefixes`).
    public var defaultsKey: String { "\(Self.keyPrefix)\(rawValue).expanded" }

    /// The namespace every section's key lives in.
    public static let keyPrefix = "ui.settings."
}

/// A place inside the Settings pane that something outside it can send the
/// operator to — a connect error's "Open Vocoder Settings…", say.
public enum SettingsAnchor: Hashable, Sendable {
    /// Settings → Hardware: the sticks, and adding one.
    case hardware
    /// Settings → Vocoders: which vocoder each mode uses.
    case vocoders
    /// Settings → EchoLink: the callsign, password and login.
    case echolink

    /// The section the anchor sits in. A jump opens this section first: a
    /// folded section has no rows to scroll to. A `switch` with no `default`,
    /// so a new anchor cannot compile without naming its section.
    public var section: SettingsSectionID {
        switch self {
        case .hardware: return .hardware
        case .vocoders: return .vocoders
        case .echolink: return .echolink
        }
    }
}

/// Which Settings sections are open, remembered across launches.
///
/// One object for all fourteen rather than an `@AppStorage` per section,
/// because Expand All, ⌥-click and anchor jumps all act on every section at
/// once, and the header's "Expand All / Collapse All" label has to know
/// whether anything is still folded. Each section still has its own
/// preferences key, so the state on disk is the same either way.
@MainActor
@Observable
public final class SettingsDisclosure {
    public private(set) var expanded: Set<SettingsSectionID>

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = ProcessStorage.defaults) {
        self.defaults = defaults
        expanded = Set(
            SettingsSectionID.shown.filter { id in
                (defaults.object(forKey: id.defaultsKey) as? Bool) ?? id.defaultExpanded
            })
    }

    public func isExpanded(_ id: SettingsSectionID) -> Bool { expanded.contains(id) }

    public func setExpanded(_ id: SettingsSectionID, _ open: Bool) {
        if open { expanded.insert(id) } else { expanded.remove(id) }
        defaults.set(open, forKey: id.defaultsKey)
    }

    /// Flip one section. With `all`, the ⌥-click: every section takes the
    /// state this one is moving to, as Finder's outline does.
    public func toggle(_ id: SettingsSectionID, all: Bool = false) {
        let open = !isExpanded(id)
        if all { setAll(open) } else { setExpanded(id, open) }
    }

    /// True once nothing is folded — the header then offers Collapse All.
    public var allExpanded: Bool { SettingsSectionID.shown.allSatisfy(isExpanded) }

    public func setAll(_ open: Bool) {
        for id in SettingsSectionID.shown { setExpanded(id, open) }
    }

    /// Open the section `anchor` sits in. Returns whether it had to open, so
    /// the caller knows to wait for its rows to mount before scrolling.
    @discardableResult
    public func reveal(_ anchor: SettingsAnchor) -> Bool {
        guard !isExpanded(anchor.section) else { return false }
        setExpanded(anchor.section, true)
        return true
    }
}
