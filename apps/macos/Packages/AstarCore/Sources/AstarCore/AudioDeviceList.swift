// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// Turns a raw CoreAudio device-name list into the list a picker may honestly
/// offer (astar-9d41).
///
/// Two different gadgets can report the same name: an ICOM IC-7300 and an
/// AllScan UCI150 both enumerate as "USB Audio Device". That matters because a
/// device's name IS its identity in astar: the engine is asked for a device by
/// name, and `find_device` (`crates/astar-console/src/session.rs`) refuses a
/// name that more than one device has. So choosing a shared name opens neither
/// device. (System Default is not looked up that way: with a shared name it
/// opens the first device that has it, which may not be the Mac's default.)
///
/// A picker listing both therefore offers a choice that does not exist. Worse,
/// SwiftUI needs unique `ForEach` ids and unique `.tag`s: two rows carrying the
/// same name are one identity to SwiftUI, so both render as selected — the
/// symptom that surfaced this.
///
/// The honest response is to show one entry per distinct name, and to say
/// plainly that a collision happened and that the name can't be opened. The fix
/// a person has today is to unplug one of the two. Renaming is not one: CoreAudio
/// lets only aggregate devices, made in Audio MIDI Setup, change their name. For
/// USB, built-in and display audio, and for BlackHole, the name is read-only
/// (`kAudioObjectPropertyName` is not settable, checked 2026-12-27).
///
/// Collapsing here is a stopgap for the name-as-identity model, not a defence
/// of it. Stable per-device identity (`kAudioDevicePropertyDeviceUID`) is the
/// real repair; it needs an engine change, because cpal 0.15 keeps its
/// `audio_device_id` `pub(crate)` with no public accessor.
public enum AudioDeviceList {

    /// The device names a picker may offer: one entry per distinct name, in
    /// enumeration order.
    ///
    /// A shared name keeps the place of its FIRST occurrence, so the list does
    /// not reorder. Comparison is exact: names differing only in case are two
    /// names, and both survive.
    public static func selectable(from names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// Names that appeared more than once, each reported once, in order of
    /// first appearance. Empty when every name is distinct.
    public static func duplicated(in names: [String]) -> [String] {
        var counts = [String: Int]()
        for name in names { counts[name, default: 0] += 1 }
        var seen = Set<String>()
        return names.filter { counts[$0, default: 0] > 1 && seen.insert($0).inserted }
    }

    /// User-facing explanation of a name collision, or `nil` when there is
    /// none. Names the offenders and points at the fix that works today.
    public static func collisionWarning(for names: [String]) -> String? {
        let dupes = duplicated(in: names)
        guard !dupes.isEmpty else { return nil }
        let quoted = dupes.map { "\u{201C}\($0)\u{201D}" }
        let subject: String
        switch quoted.count {
        case 1: subject = "More than one device is called \(quoted[0])"
        case 2: subject = "Devices share the names \(quoted[0]) and \(quoted[1])"
        default:
            let head = quoted.dropLast().joined(separator: ", ")
            subject = "Devices share the names \(head), and \(quoted[quoted.count - 1])"
        }
        return
            "\(subject). astar can't tell them apart, so it can't open the one you choose. "
            + "Unplug one of them."
    }

    /// Collision warning limited to the devices actually in use.
    ///
    /// The main page uses this rather than the unconditional form: a clash
    /// among devices you have not selected does not affect the rig you are
    /// running, and a permanent warning about someone else's hardware is noise
    /// that teaches people to ignore the banner. Settings keeps the
    /// unconditional form — there you are choosing devices, so a clash you have
    /// not selected yet is exactly what you need to know.
    ///
    /// A `nil` selection is the system default: astar did not choose it and
    /// cannot name it, so there is nothing honest to warn about.
    ///
    /// Direction matters. A name duplicated among outputs but unique among
    /// inputs is perfectly addressable as an input, so selecting it there does
    /// not warn.
    public static func collisionWarning(
        inputs: [String], outputs: [String],
        selectedInput: String?, selectedOutput: String?
    ) -> String? {
        var affected = [String]()
        if let selectedInput, duplicated(in: inputs).contains(selectedInput) {
            affected.append(selectedInput)
        }
        if let selectedOutput, duplicated(in: outputs).contains(selectedOutput),
            !affected.contains(selectedOutput)
        {
            affected.append(selectedOutput)
        }
        guard !affected.isEmpty else { return nil }
        return collisionWarning(for: affected.flatMap { [$0, $0] })
    }

    /// Whether this selection names a device that more than one gadget answers
    /// to — the flag behind the red picker border and its exclamation mark.
    ///
    /// `names` IS the direction: pass the input list for an input picker. A name
    /// unique among inputs is addressable there even when it clashes among
    /// outputs, so the two pickers can legitimately disagree.
    ///
    /// `nil` is the system default and is never flagged: astar did not choose it
    /// and cannot name it.
    public static func isAmbiguous(_ selection: String?, in names: [String]) -> Bool {
        guard let selection else { return false }
        return duplicated(in: names).contains(selection)
    }

    /// One short line for under a picker whose selection is ambiguous, or `nil`.
    ///
    /// Deliberately just the fact, not the fix: it sits in a narrow column under
    /// a control, and the how-to-fix ("unplug one of them") is
    /// carried by the main-page banner where there is room to read it.
    public static func ambiguityNote(for selection: String?, in names: [String]) -> String? {
        guard let selection, isAmbiguous(selection, in: names) else { return nil }
        return "More than one device is called \u{201C}\(selection)\u{201D}."
    }

    /// Whether a stored selection still exists in the current device list.
    /// `nil` — the system default — is always present.
    public static func isPresent(_ selection: String?, in names: [String]) -> Bool {
        guard let selection else { return true }
        return names.contains(selection)
    }
}
