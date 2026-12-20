// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class DmrTalkgroupsFeedTests: XCTestCase {
    private let envelope = """
        {
          "talkgroups": [
            {"tg": 91, "name": "Test Worldwide"},
            {"tg": 3100, "name": "Test Local"}
          ],
          "count": 2,
          "generated": "2026-12-18T00:00:00Z",
          "client_refresh_days": 3,
          "attribution": "  Reflector data provided by DVRef — https://dvref.com/  ",
          "license": "CC BY 4.0"
        }
        """

    func testEnvelopeDecodesRowsAndMetadata() {
        let list = DmrTalkgroups.decodeList(Data(envelope.utf8))
        XCTAssertEqual(
            list.talkgroups,
            [DmrTalkgroup(tg: 91, name: "Test Worldwide"), DmrTalkgroup(tg: 3100, name: "Test Local")])
        XCTAssertEqual(list.attribution, "Reflector data provided by DVRef — https://dvref.com/")
        XCTAssertEqual(list.license, "CC BY 4.0")
        XCTAssertEqual(list.refreshDays, 3)
    }

    func testMissingRefreshDaysIsSeven() {
        let json = #"{"talkgroups":[{"tg":91,"name":"Test Worldwide"}]}"#
        XCTAssertEqual(DmrTalkgroups.decodeList(Data(json.utf8)).refreshDays, 7)
        let zero = #"{"talkgroups":[],"client_refresh_days":0}"#
        XCTAssertEqual(DmrTalkgroups.decodeList(Data(zero.utf8)).refreshDays, 7)
    }

    func testBareArrayGivesDefaults() {
        let list = DmrTalkgroups.decodeList(Data(#"[{"tg":91,"name":"Test Worldwide"}]"#.utf8))
        XCTAssertEqual(list.talkgroups.count, 1)
        XCTAssertNil(list.attribution)
        XCTAssertNil(list.license)
        XCTAssertEqual(list.refreshDays, 7)
    }

    func testGarbageAndEmptyGiveEmptyList() {
        XCTAssertEqual(DmrTalkgroups.decodeList(Data()), .empty)
        XCTAssertEqual(DmrTalkgroups.decodeList(Data("nope".utf8)), .empty)
    }

    func testDecodeWrapperStillReturnsRows() {
        XCTAssertEqual(DmrTalkgroups.decode(Data(envelope.utf8)).count, 2)
    }

    func testCredit() {
        let named = DmrTalkgroups.decodeList(Data(envelope.utf8))
        XCTAssertEqual(
            named.credit, "Reflector data provided by DVRef — https://dvref.com/ · CC BY 4.0")
        XCTAssertEqual(DmrTalkgroupList.empty.credit, "Talkgroups from DVRef · CC BY 4.0")
    }

    func testListURLResolvesAgainstFeed() {
        let feed = URL(string: "https://example.invalid/hamcall-db/api/v1/reflectors.json")!
        XCTAssertEqual(
            DmrTalkgroups.listURL(path: "reflectors/dmr/x/talkgroups.json", feedURL: feed)?
                .absoluteString,
            "https://example.invalid/hamcall-db/api/v1/reflectors/dmr/x/talkgroups.json")
    }

    func testListURLRejectsEscapes() {
        let feed = URL(string: "https://example.invalid/hamcall-db/api/v1/reflectors.json")!
        for bad in [
            "https://evil.invalid/x.json", "//evil.invalid/x", "/x.json", "../x.json",
            "reflectors/../../x.json", "", "reflectors/%2e%2e/%2e%2e/x.json",
            "reflectors/%2E%2E/x.json", "a\\b/x.json", "x:y/z.json", "a/b.json?q=1",
            "a/b.json#frag", "reflectors/%2e/x.json", "a/%ZZ.json",
        ] {
            XCTAssertNil(DmrTalkgroups.listURL(path: bad, feedURL: feed), bad)
        }
    }

    func testRowTalkgroupsPathDecodesLeniently() throws {
        let ok = #"{"network":"dmr","id":"1","talkgroups":"reflectors/dmr/1/talkgroups.json"}"#
        let bad = #"{"network":"dmr","id":"1","talkgroups":5}"#
        XCTAssertEqual(
            try JSONDecoder().decode(DirectoryEntry.self, from: Data(ok.utf8)).talkgroupsPath,
            "reflectors/dmr/1/talkgroups.json")
        XCTAssertNil(
            try JSONDecoder().decode(DirectoryEntry.self, from: Data(bad.utf8)).talkgroupsPath)
    }

    func testCreditForTgifShapeIsTheAttributionAlone() {
        let data = Data(
            #"{"attribution":"Talkgroup list provided by TGIF Network — https://tgif.network/","license":"mixed","talkgroups":[{"tg":1,"name":"a"}]}"#
                .utf8)
        XCTAssertEqual(
            DmrTalkgroups.decodeList(data).credit,
            "Talkgroup list provided by TGIF Network — https://tgif.network/")
    }

    func testCreditWithAttributionAndNoLicenceIsTheAttributionAlone() {
        let list = DmrTalkgroupList(attribution: "Example Net")
        XCTAssertEqual(list.credit, "Example Net")
        XCTAssertEqual(DmrTalkgroupList(attribution: "X", license: "").credit, "X")
        XCTAssertEqual(DmrTalkgroupList(attribution: "X", license: "whatever").credit, "X")
    }

    func testCreditAppendsAKnownLicence() {
        XCTAssertEqual(
            DmrTalkgroupList(attribution: "X", license: "CC BY 4.0").credit, "X · CC BY 4.0")
        XCTAssertEqual(
            DmrTalkgroupList(attribution: "X", license: "cc-by-sa-4.0").credit, "X · cc-by-sa-4.0")
        XCTAssertEqual(DmrTalkgroupList(attribution: "X", license: "CC0 1.0").credit, "X · CC0 1.0")
    }
}
