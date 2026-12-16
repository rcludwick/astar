// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// Every sentence Send Picture shows or speaks, in one pure place, so the
/// card, the sheet and VoiceOver can never word the same thing differently.
public enum SstvSendText {
    /// How long something takes, rounded up to a whole second: "1 min 18 s",
    /// "42 s", "2 min".
    public static func duration(_ seconds: Double) -> String {
        let whole = wholeSeconds(seconds.rounded(.up))
        let (minutes, rest) = (whole / 60, whole % 60)
        if minutes == 0 { return "\(rest) s" }
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }

    public static func takes(_ seconds: Double) -> String {
        "Takes \(duration(seconds)). Your transmitter is keyed the whole time."
    }

    public static func tooLong(timeoutSeconds: Int) -> String {
        "This is longer than your transmit time-out (\(duration(Double(timeoutSeconds)))). "
            + "Raise the time-out in Settings → Transmit, or pick a shorter mode."
    }

    public static let echolinkNote = "EchoLink’s voice codec softens pictures."

    /// The sheet is open and its call has gone.
    static let noCallNow = "The call has ended."

    static func cannotRead(_ name: String) -> String { "astar can’t read \(name) as an image." }

    /// The engine could not fit the image to the mode. `detail` is its own
    /// text for why, which may be empty.
    static func prepareFailed(_ detail: String) -> String {
        "The picture could not be prepared." + (detail.isEmpty ? "" : " \(detail)")
    }

    static let noMode = "There is no mode to send it in."

    /// The card's line for a picture, whatever it is doing.
    public static func progress(_ outgoing: SstvOutgoing) -> String {
        switch outgoing.phase {
        case .starting:
            return "Starting…"
        case .sending(let sent, let total):
            // The total rounds up, so it is the length the sheet gave. The
            // time gone rounds down, so it never shows a second that has not
            // gone.
            let totalSecs = wholeSeconds(total.rounded(.up))
            let sentSecs = min(wholeSeconds(sent), totalSecs)
            return "Sending \(outgoing.mode) · \(clock(sentSecs)) of \(clock(totalSecs))"
        case .ended(let end, _):
            return ended(end)
        }
    }

    /// How a picture ended. "Time limit" covers both the transmit time-out
    /// and EchoLink's own cap on one transmission.
    public static func ended(_ end: PictureEnd) -> String {
        switch end {
        case .sent: return "Picture sent"
        case .cancelled: return "Stopped"
        case .timedOut: return "Cut off by the transmit time limit"
        case .callEnded: return "The call ended"
        }
    }

    /// Why the engine would not send. `nil` is a failure it gave no reason
    /// for.
    public static func refusal(_ refusal: PictureRefusal?) -> String {
        switch refusal {
        case nil, .engine: return "The picture could not be sent."
        case .notAllowed: return "Sending pictures is turned off in Settings → SSTV."
        case .noCall: return "There is no call to send a picture on."
        case .wrongNetwork(let network):
            return cannotCarry(network.isEmpty ? "This network" : network)
        case .tooLong(_, let timeout): return tooLong(timeoutSeconds: wholeSeconds(timeout))
        case .onAir: return onAir
        }
    }

    // Why Send Picture is greyed out.

    static func cannotCarry(_ network: String) -> String { "\(network) can’t carry a picture" }
    static let onAir = "Not while transmitting"
    static let receiving = "Not while a picture is being received"
    static let listenOnly = "Not while transmitting is disabled"

    /// "0:32".
    private static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Whole seconds from a number the engine reported, kept in a range that
    /// always converts.
    private static func wholeSeconds(_ seconds: Double) -> Int {
        seconds.isFinite ? Int(min(max(seconds, 0), 86_400)) : 0
    }
}
