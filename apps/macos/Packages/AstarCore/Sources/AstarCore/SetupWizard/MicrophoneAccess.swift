// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AVFoundation
import Foundation

/// Where microphone permission stands, in the three words the wizard needs.
public enum MicrophoneAccess: Equatable, Sendable {
    /// macOS has not asked yet; pressing the button will show its prompt.
    case notAsked
    case granted
    /// Denied, or blocked by a profile. Only System Settings can change it.
    case refused

    /// Opens System Settings at Privacy & Security, Microphone.
    public static let privacyURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!

    public init(_ status: AVAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notAsked
        case .authorized: self = .granted
        default: self = .refused
        }
    }
}

/// Reads and requests microphone permission. A protocol so tests and the
/// wizard's pictures never touch the real permission.
public protocol MicrophoneAuthorizing {
    var status: MicrophoneAccess { get }
    func request() async -> Bool
}

/// The real thing, over `AVCaptureDevice`. `request()` shows the macOS prompt
/// only when the status is still `notAsked`; the wizard calls it only from a
/// button the person pressed.
public struct SystemMicrophoneAuthorizing: MicrophoneAuthorizing {
    public init() {}

    public var status: MicrophoneAccess {
        MicrophoneAccess(AVCaptureDevice.authorizationStatus(for: .audio))
    }

    public func request() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
}
