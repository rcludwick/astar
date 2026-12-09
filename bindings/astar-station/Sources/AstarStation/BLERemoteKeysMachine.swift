// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
// BLERemoteKeysMachine.swift — a button's extra keys (volume, repeater), over
// the astar-sys `iax_bleptt_remote_*` C-ABI.
//
// The engine decides what a report byte means: which key is held, when a
// volume key repeats, and whether the repeater key was tapped or held. This
// file only translates.

import CAstarStation

/// What a remote key press asks the app to do.
public enum BLERemoteAction: Equatable, Sendable {
    case volumeUp, volumeDown, repeaterNext, repeaterPrevious
}

/// The engine's remote-keys machine for one button. Single-threaded: drive it
/// from one actor. The handle is freed in `deinit`.
public final class BLERemoteKeysMachine {
    private let raw: OpaquePointer

    /// Creates a machine for `device`, or nil when its row has no extra keys.
    public init?(device: BLEButtonDevice) {
        guard let raw = iax_bleptt_remote_new(UInt(device.index)) else { return nil }
        self.raw = raw
    }

    deinit {
        iax_bleptt_remote_free(raw)
    }

    /// Feed one report byte at `nowMS` (a monotonic offset from any origin).
    public func report(_ byte: UInt8, nowMS: UInt64) -> BLERemoteAction? {
        Self.action(iax_bleptt_remote_report(raw, byte, nowMS))
    }

    /// Let time pass to `nowMS`, for a held key's repeat or hold.
    public func tick(nowMS: UInt64) -> BLERemoteAction? {
        Self.action(iax_bleptt_remote_tick(raw, nowMS))
    }

    /// Forget any held key, for when the device goes away.
    public func reset() {
        iax_bleptt_remote_reset(raw)
    }

    private static func action(_ code: Int32) -> BLERemoteAction? {
        switch code {
        case 1: return .volumeUp
        case 2: return .volumeDown
        case 3: return .repeaterNext
        case 4: return .repeaterPrevious
        default: return nil
        }
    }
}
