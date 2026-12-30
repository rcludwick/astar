// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

/// Every icon astar draws: its SF Symbol, and the Material Symbol that stands
/// in for it on Android. One case per SF Symbol, named for its job where it
/// has one and for the picture where it has several.
///
/// The order here is the order of `apps/android/icons/SOURCE.md` and of the
/// icon gallery.
public enum AstarIcon: String, CaseIterable, Sendable {
    // Networks
    case antenna
    case radioWaves
    case waveform
    case dstar
    case ysf
    case nxdn
    case p25
    case stack
    case echoLink

    // Settings sections
    case profile
    case key
    case dmrSettings
    case nxdnSettings
    case idCard
    case cpu
    case memoryChip
    case microphone
    case timer
    case directory
    case record
    case pictures
    case backup
    case star

    // Calls and audio
    case hangUp
    case callEnded
    case dialpad
    case asterisk
    case send
    case recording
    case stop
    case stopCircle
    case speakerOn
    case speakerOff
    case microphoneCircle
    case microphoneOff
    case headphones
    case sliders
    case settings
    case slowData
    case recent

    // Actions
    case plus
    case minus
    case close
    case cancel
    case cancelFill
    case check
    case trash
    case search
    case refresh
    case reset
    case reconnect
    case merge
    case arrowUp
    case reveal
    case conceal
    case folder
    case picture
    case gallery
    case dragHandle

    // Arrows and choices
    case chevronDown
    case chevronUp
    case chevronLeft
    case chevronRight
    case popUp
    case circle
    case circleDashed
    case radioSelected
    case unticked
    case ticked
    case starFill

    // Status
    case success
    case verified
    case noticeCircle
    case noticeCircleFill
    case warning
    case warningFill
    case failed
    case failedFill
    case info
    case question
    case busy
    case minusCircle
    case unavailable
    case inTesting

    // People, security and hardware
    case person
    case group
    case signIn
    case keyFill
    case locked
    case lockedFill
    case unlocked
    case lockShield
    case link
    case list
    case checklist
    case guide
    case keyboard
    case cable
    case bluetoothButton
    case bluetoothButtonFill
    case debug
    case debugFill

    /// The SF Symbol's name. Each one is in macOS 14 and iOS 17.
    public var sfSymbol: String {
        switch self {
        case .antenna: "antenna.radiowaves.left.and.right"
        case .radioWaves: "dot.radiowaves.left.and.right"
        case .waveform: "waveform"
        case .dstar: "waveform.circle"
        case .ysf: "waveform.badge.plus"
        case .nxdn: "waveform.badge.magnifyingglass"
        case .p25: "waveform.path"
        case .stack: "square.stack.3d.up"
        case .echoLink: "person.2.wave.2"
        case .profile: "person.crop.circle"
        case .key: "key"
        case .dmrSettings: "number.circle"
        case .nxdnSettings: "number.square"
        case .idCard: "person.text.rectangle"
        case .cpu: "cpu"
        case .memoryChip: "memorychip"
        case .microphone: "mic"
        case .timer: "timer"
        case .directory: "list.bullet.rectangle"
        case .record: "record.circle"
        case .pictures: "photo.on.rectangle"
        case .backup: "archivebox"
        case .star: "star"
        case .hangUp: "phone.down.fill"
        case .callEnded: "phone.down.circle.fill"
        case .dialpad: "circle.grid.3x3.fill"
        case .asterisk: "asterisk"
        case .send: "paperplane.fill"
        case .recording: "record.circle.fill"
        case .stop: "stop.fill"
        case .stopCircle: "stop.circle.fill"
        case .speakerOn: "speaker.wave.2"
        case .speakerOff: "speaker.slash"
        case .microphoneCircle: "mic.circle"
        case .microphoneOff: "mic.slash"
        case .headphones: "headphones"
        case .sliders: "slider.horizontal.3"
        case .settings: "gearshape"
        case .slowData: "text.bubble"
        case .recent: "clock.arrow.circlepath"
        case .plus: "plus"
        case .minus: "minus"
        case .close: "xmark"
        case .cancel: "xmark.circle"
        case .cancelFill: "xmark.circle.fill"
        case .check: "checkmark"
        case .trash: "trash"
        case .search: "magnifyingglass"
        case .refresh: "arrow.clockwise"
        case .reset: "arrow.counterclockwise"
        case .reconnect: "arrow.triangle.2.circlepath"
        case .merge: "arrow.triangle.merge"
        case .arrowUp: "arrow.up"
        case .reveal: "eye"
        case .conceal: "eye.slash"
        case .folder: "folder"
        case .picture: "photo"
        case .gallery: "photo.on.rectangle.angled"
        case .dragHandle: "line.3.horizontal"
        case .chevronDown: "chevron.down"
        case .chevronUp: "chevron.up"
        case .chevronLeft: "chevron.left"
        case .chevronRight: "chevron.right"
        case .popUp: "chevron.up.chevron.down"
        case .circle: "circle"
        case .circleDashed: "circle.dashed"
        case .radioSelected: "largecircle.fill.circle"
        case .unticked: "square"
        case .ticked: "checkmark.square.fill"
        case .starFill: "star.fill"
        case .success: "checkmark.circle.fill"
        case .verified: "checkmark.seal.fill"
        case .noticeCircle: "exclamationmark.circle"
        case .noticeCircleFill: "exclamationmark.circle.fill"
        case .warning: "exclamationmark.triangle"
        case .warningFill: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon"
        case .failedFill: "xmark.octagon.fill"
        case .info: "info.circle"
        case .question: "questionmark.circle"
        case .busy: "ellipsis.circle"
        case .minusCircle: "minus.circle"
        case .unavailable: "slash.circle"
        case .inTesting: "testtube.2"
        case .person: "person.fill"
        case .group: "person.3.fill"
        case .signIn: "person.badge.key"
        case .keyFill: "key.fill"
        case .locked: "lock"
        case .lockedFill: "lock.fill"
        case .unlocked: "lock.open"
        case .lockShield: "lock.shield"
        case .link: "link"
        case .list: "list.bullet"
        case .checklist: "checklist"
        case .guide: "book"
        case .keyboard: "keyboard"
        case .cable: "cable.connector"
        case .bluetoothButton: "button.horizontal.top.press"
        case .bluetoothButtonFill: "button.horizontal.top.press.fill"
        case .debug: "ladybug"
        case .debugFill: "ladybug.fill"
        }
    }

    /// The Material Symbols Rounded name, with `_fill` for the filled one. Its
    /// picture is `apps/android/icons/ms_<name>.svg`.
    public var materialSymbol: String {
        switch self {
        case .antenna: "cell_tower"
        case .radioWaves: "sensors"
        case .waveform: "graphic_eq"
        case .dstar: "cadence"
        case .ysf: "equalizer"
        case .nxdn: "troubleshoot"
        case .p25: "earthquake"
        case .stack: "layers"
        case .echoLink: "record_voice_over"
        case .profile: "account_circle"
        case .key: "key"
        case .dmrSettings: "tag"
        case .nxdnSettings: "pin"
        case .idCard: "id_card"
        case .cpu: "memory"
        case .memoryChip: "memory_alt"
        case .microphone: "mic"
        case .timer: "timer"
        case .directory: "list_alt"
        case .record: "adjust"
        case .pictures: "photo_library"
        case .backup: "inventory_2"
        case .star: "star"
        case .hangUp: "call_end_fill"
        case .callEnded: "call_end_fill"
        case .dialpad: "dialpad_fill"
        case .asterisk: "asterisk"
        case .send: "send_fill"
        case .recording: "radio_button_checked_fill"
        case .stop: "stop_fill"
        case .stopCircle: "stop_circle_fill"
        case .speakerOn: "volume_up"
        case .speakerOff: "volume_off"
        case .microphoneCircle: "mic"
        case .microphoneOff: "mic_off"
        case .headphones: "headphones"
        case .sliders: "tune"
        case .settings: "settings"
        case .slowData: "chat"
        case .recent: "history"
        case .plus: "add"
        case .minus: "remove"
        case .close: "close"
        case .cancel: "cancel"
        case .cancelFill: "cancel_fill"
        case .check: "check"
        case .trash: "delete"
        case .search: "search"
        case .refresh: "refresh"
        case .reset: "replay"
        case .reconnect: "sync"
        case .merge: "merge"
        case .arrowUp: "arrow_upward"
        case .reveal: "visibility"
        case .conceal: "visibility_off"
        case .folder: "folder"
        case .picture: "image"
        case .gallery: "gallery_thumbnail"
        case .dragHandle: "drag_handle"
        case .chevronDown: "keyboard_arrow_down"
        case .chevronUp: "keyboard_arrow_up"
        case .chevronLeft: "chevron_left"
        case .chevronRight: "chevron_right"
        case .popUp: "unfold_more"
        case .circle: "circle"
        case .circleDashed: "circle"
        case .radioSelected: "radio_button_checked"
        case .unticked: "check_box_outline_blank"
        case .ticked: "check_box_fill"
        case .starFill: "star_fill"
        case .success: "check_circle_fill"
        case .verified: "verified_fill"
        case .noticeCircle: "error"
        case .noticeCircleFill: "error_fill"
        case .warning: "warning"
        case .warningFill: "warning_fill"
        case .failed: "dangerous"
        case .failedFill: "dangerous_fill"
        case .info: "info"
        case .question: "help"
        case .busy: "pending"
        case .minusCircle: "do_not_disturb_on"
        case .unavailable: "block"
        case .inTesting: "science"
        case .person: "person_fill"
        case .group: "groups_fill"
        case .signIn: "passkey"
        case .keyFill: "key_fill"
        case .locked: "lock"
        case .lockedFill: "lock_fill"
        case .unlocked: "lock_open"
        case .lockShield: "shield_lock"
        case .link: "link"
        case .list: "format_list_bulleted"
        case .checklist: "checklist"
        case .guide: "menu_book"
        case .keyboard: "keyboard"
        case .cable: "cable"
        case .bluetoothButton: "touch_app"
        case .bluetoothButtonFill: "touch_app_fill"
        case .debug: "bug_report"
        case .debugFill: "bug_report_fill"
        }
    }
}
