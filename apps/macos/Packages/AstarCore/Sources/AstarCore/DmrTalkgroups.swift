// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// One talkgroup on one DMR network, as a directory would publish it.
///
/// `name` is publisher free text and may carry markup, like every other
/// string in the feed — show it as text, never as markup.
public struct DmrTalkgroup: Equatable, Codable, Sendable, Identifiable {
    /// The number the operator dials. 24-bit on the wire.
    public let tg: UInt32
    public let name: String

    public var id: UInt32 { tg }

    public init(tg: UInt32, name: String) {
        self.tg = tg
        self.name = name
    }
}

/// The talkgroup list for one DMR system, when the directory has one.
///
/// `DmrTalkgroupDirectory` fetches `api/v1/reflectors/dmr/<system>/talkgroups.json`
/// from hamcall-db when a server is picked and caches it on disk. A network
/// with no list, or a list that cannot be read, decodes to `[]`, and that is
/// a complete product rather than a broken one. A DMR talkgroup is a number
/// the operator types — it is how every DMR radio codeplug on earth works —
/// and a list only ever saves the typing.
public enum DmrTalkgroups {
    /// Decode `api/v1/reflectors/dmr/<system>/talkgroups.json`.
    ///
    /// An absent or malformed list is an EMPTY list, never an error: the
    /// number field stays usable either way, so there is nothing for a caller
    /// to do with a thrown error but ignore it.
    ///
    /// Both shapes are accepted — a bare array and a `{"talkgroups": [...]}`
    /// envelope — so an unexpected envelope costs a shrug, not a
    /// release. A row without a
    /// usable number is dropped; the ones around it are not.
    public static func decode(_ data: Data) -> [DmrTalkgroup] {
        decodeList(data).talkgroups
    }

    /// Decode the whole file: rows plus the credit and refresh hints. Never
    /// throws; anything unreadable is `.empty`, a bare array gets defaults.
    public static func decodeList(_ data: Data) -> DmrTalkgroupList {
        guard !data.isEmpty else { return .empty }
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(Envelope.self, from: data) {
            var list = DmrTalkgroupList(talkgroups: usable(envelope.talkgroups))
            list.attribution = trimmed(envelope.attribution)
            list.license = trimmed(envelope.license)
            if let days = envelope.client_refresh_days, days >= 1 { list.refreshDays = days }
            return list
        }
        if let bare = try? decoder.decode([Row].self, from: data) {
            return DmrTalkgroupList(talkgroups: usable(bare))
        }
        return .empty
    }

    /// Resolve a row's relative path against the reflector feed URL.
    /// `nil` for an absolute URL, another scheme or host, a leading `/`, any
    /// `..` segment, or an empty path: a published row must not steer the app
    /// to a different server.
    public static func listURL(path: String, feedURL: URL) -> URL? {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, !p.hasPrefix("/"), !p.contains("\\"), !p.contains(":"),
            !p.contains("?"), !p.contains("#")
        else { return nil }
        // Check dot segments on the decoded text too, so `%2e%2e` cannot climb
        // on a server that normalises after decoding.
        guard let decoded = p.removingPercentEncoding, !decoded.contains("\\"),
            !decoded.contains(":"), !decoded.hasPrefix("/")
        else { return nil }
        for text in [p, decoded] {
            let segments = text.split(separator: "/", omittingEmptySubsequences: false)
            if segments.contains("..") || segments.contains(".") { return nil }
        }
        guard let resolved = URL(string: p, relativeTo: feedURL)?.absoluteURL,
            resolved.scheme == feedURL.scheme, resolved.host == feedURL.host,
            resolved.port == feedURL.port
        else { return nil }
        let base = feedURL.deletingLastPathComponent().path
        guard resolved.path.hasPrefix(base) else { return nil }
        return resolved
    }

    private static func trimmed(_ s: String?) -> String? {
        let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private static func usable(_ rows: [Row]) -> [DmrTalkgroup] {
        rows.compactMap { row in
            guard let tg = row.tg, tg > 0, tg <= DmrDial.maxTalkgroup else { return nil }
            let name = (row.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return DmrTalkgroup(tg: tg, name: name.isEmpty ? String(tg) : name)
        }
    }

    /// Lenient by design, exactly as `DirectoryEntry`'s own decoder is: a row
    /// whose fields are the wrong type reads as absent rather than throwing,
    /// so one bad entry cannot take a whole network's list with it.
    private struct Row: Decodable {
        let tg: UInt32?
        let name: String?

        private enum CodingKeys: String, CodingKey { case tg, name }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tg = (try? c.decodeIfPresent(UInt32.self, forKey: .tg)) ?? nil
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
        }
    }

    private struct Envelope: Decodable {
        let talkgroups: [Row]
        let attribution: String?
        let license: String?
        let client_refresh_days: Int?

        private enum CodingKeys: String, CodingKey {
            case talkgroups, attribution, license, client_refresh_days
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            talkgroups = try c.decode([Row].self, forKey: .talkgroups)
            attribution = (try? c.decodeIfPresent(String.self, forKey: .attribution)) ?? nil
            license = (try? c.decodeIfPresent(String.self, forKey: .license)) ?? nil
            client_refresh_days = (try? c.decodeIfPresent(Int.self, forKey: .client_refresh_days)) ?? nil
        }
    }
}

/// One decoded talkgroup file: the rows and what the publisher asks of us.
public struct DmrTalkgroupList: Equatable, Sendable {
    public var talkgroups: [DmrTalkgroup]
    /// The file's `attribution`, trimmed; `nil` if absent or empty.
    public var attribution: String?
    public var license: String?
    /// `client_refresh_days`, 7 when absent or below 1.
    public var refreshDays: Int

    public init(
        talkgroups: [DmrTalkgroup] = [], attribution: String? = nil, license: String? = nil,
        refreshDays: Int = 7
    ) {
        self.talkgroups = talkgroups
        self.attribution = attribution
        self.license = license
        self.refreshDays = refreshDays
    }

    public static let empty = DmrTalkgroupList()

    /// The line shown under the list: the file's own attribution when it has
    /// one, followed by its licence only when that is a licence we recognise
    /// ("mixed" or anything else unknown says nothing, and astar does not
    /// invent one); else a fixed DVRef credit.
    public var credit: String {
        if let attribution {
            if let license, Self.isKnownLicense(license) {
                return "\(attribution) · \(license)"
            }
            return attribution
        }
        return "Talkgroups from DVRef · CC BY 4.0"
    }

    private static func isKnownLicense(_ license: String) -> Bool {
        let l = license.lowercased()
        return ["cc by", "cc-by", "cc0", "cc-0", "odbl", "odc-by", "pddl"].contains {
            l.hasPrefix($0)
        }
    }
}
