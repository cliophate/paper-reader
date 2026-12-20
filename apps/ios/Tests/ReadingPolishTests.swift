import Foundation
import XCTest
@testable import Paper

final class ReadingPolishTests: XCTestCase {
    func testBriefingFeedbackRoundTripsAndRejectsUnknownValues() throws {
        let cases: [(BriefingFeedback, String, String)] = [
            (.useful, "useful", "Useful"),
            (.tooBroad, "too_broad", "Too broad"),
            (.missed, "missed", "Missed"),
        ]
        for (value, raw, title) in cases {
            XCTAssertEqual(value.rawValue, raw)
            XCTAssertEqual(value.title, title)
            let encoded = try JSONEncoder().encode(value)
            XCTAssertEqual(String(decoding: encoded, as: UTF8.self), "\"\(raw)\"")
            XCTAssertEqual(try JSONDecoder().decode(BriefingFeedback.self, from: encoded), value)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(BriefingFeedback.self, from: Data(#""invalid""#.utf8)))
    }

    func testBriefingSummaryDecodesWithFeedbackAbsentNullOrSet() throws {
        let absent = Data("""
        {
          "id": "briefing-1",
          "kind": "morning",
          "subject": "Paper morning | Harbor survey",
          "createdAt": "2026-09-11T06:10:00.000Z",
          "acknowledgedAt": null,
          "entryCount": 2,
          "unreadCount": 1,
          "missingCount": 0
        }
        """.utf8)
        let decodedAbsent = try JSONDecoder().decode(BriefingSummary.self, from: absent)
        XCTAssertNil(decodedAbsent.feedback)

        let explicitNull = Data("""
        {
          "id": "briefing-2",
          "kind": "evening",
          "subject": "Paper evening | After the tide",
          "createdAt": "2026-09-11T18:00:00.000Z",
          "acknowledgedAt": "2026-09-11T19:00:00.000Z",
          "feedback": null,
          "entryCount": 1,
          "unreadCount": 0,
          "missingCount": 0
        }
        """.utf8)
        let decodedNull = try JSONDecoder().decode(BriefingSummary.self, from: explicitNull)
        XCTAssertNil(decodedNull.feedback)

        let withFeedback = Data("""
        {
          "id": "briefing-3",
          "kind": "morning",
          "subject": "Paper morning | Channel depths",
          "createdAt": "2026-09-12T06:10:00.000Z",
          "acknowledgedAt": null,
          "feedback": "too_broad",
          "entryCount": 3,
          "unreadCount": 2,
          "missingCount": 0
        }
        """.utf8)
        let decodedWithFeedback = try JSONDecoder().decode(BriefingSummary.self, from: withFeedback)
        XCTAssertEqual(decodedWithFeedback.feedback, .tooBroad)

        let roundTripped = try JSONDecoder().decode(BriefingSummary.self, from: JSONEncoder().encode(decodedWithFeedback))
        XCTAssertEqual(roundTripped, decodedWithFeedback)
    }

    func testBriefingDetailRoundTripsMutatedFeedback() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "briefing-morning", withExtension: "json"))
        var detail = try JSONDecoder().decode(BriefingDetail.self, from: Data(contentsOf: url))
        XCTAssertNil(detail.summary.feedback)
        detail.summary.feedback = .useful
        let encoded = try JSONEncoder().encode(detail)
        let decoded = try JSONDecoder().decode(BriefingDetail.self, from: encoded)
        XCTAssertEqual(decoded.summary.feedback, .useful)
        XCTAssertEqual(decoded.summary.id, detail.summary.id)
    }

    func testUnreadBriefingsStatusDecoding() throws {
        let withCount = Data(#"{"briefingConfigured":true,"unreadBriefings":3}"#.utf8)
        let status = try JSONDecoder().decode(PaperAPI.BriefingStatus.self, from: withCount)
        XCTAssertTrue(status.canGenerate)
        XCTAssertEqual(status.unreadCount, 3)

        let missingFields = Data(#"{"apiVersion":1}"#.utf8)
        let fallback = try JSONDecoder().decode(PaperAPI.BriefingStatus.self, from: missingFields)
        XCTAssertFalse(fallback.canGenerate)
        XCTAssertEqual(fallback.unreadCount, 0)

        let negative = Data(#"{"briefingConfigured":false,"unreadBriefings":-2}"#.utf8)
        let clamped = try JSONDecoder().decode(PaperAPI.BriefingStatus.self, from: negative)
        XCTAssertFalse(clamped.canGenerate)
        XCTAssertEqual(clamped.unreadCount, 0)
    }

    func testReadingPreferencesMarkReadDefaultsFallbacksAndWritePayload() throws {
        XCTAssertEqual(ReadingPreferences.Key.markRead.rawValue, "markRead")
        XCTAssertEqual(ReadingPreferences.Key.markRead.legacy, "markRead")
        XCTAssertEqual(ReadingPreferences().value(.markRead), "automatic")

        let manualJSON = Data("""
        {
          "storeId": "0123456789abcdef0123456789abcdef",
          "revision": 4,
          "generation": 1,
          "values": {
            "markRead": {"value": "manual", "revision": 4, "token": "fedcba9876543210fedcba9876543210"}
          }
        }
        """.utf8)
        let manualPrefs = try JSONDecoder().decode(ReadingPreferences.self, from: manualJSON)
        XCTAssertEqual(manualPrefs.value(.markRead), "manual")
        let token = try XCTUnwrap(manualPrefs.setting(.markRead)?.token)
        XCTAssertEqual(token, "fedcba9876543210fedcba9876543210")

        let write = ReadingPreferenceWrite(
            snapshot: manualPrefs,
            device: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            writer: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            sequence: 1,
            base: ["markRead": token],
            values: ["markRead": "automatic"]
        )
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(write)) as? [String: Any])
        XCTAssertEqual(payload["action"] as? String, "edit")
        XCTAssertEqual(payload["knownRevision"] as? Int, 4)
        XCTAssertEqual(payload["generation"] as? Int, 1)
        XCTAssertEqual(payload["base"] as? [String: String], ["markRead": token])
        XCTAssertEqual(payload["values"] as? [String: String], ["markRead": "automatic"])

        let unknownJSON = Data("""
        {
          "revision": 5,
          "generation": 1,
          "values": {
            "markRead": {"value": "never", "revision": 5, "token": "11111111111111111111111111111111"}
          }
        }
        """.utf8)
        let unknownPrefs = try JSONDecoder().decode(ReadingPreferences.self, from: unknownJSON)
        XCTAssertEqual(unknownPrefs.value(.markRead), "automatic")
    }

    @MainActor
    func testReadingSettingsRespectsCachedMarkReadOfflineAndWaitsWhileOnlineUnloaded() throws {
        let suite = "ReadingPolishTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = ReadingSettings(defaults: defaults)
        XCTAssertFalse(initial.loaded)
        XCTAssertTrue(initial.autoMarkRead)
        XCTAssertFalse(initial.shouldAutoMarkRead(offline: false))
        XCTAssertTrue(initial.shouldAutoMarkRead(offline: true))

        defaults.set(MarkReadMode.manual.rawValue, forKey: ReadingSettings.cachedMarkReadKey)
        let manual = ReadingSettings(defaults: defaults)
        XCTAssertFalse(manual.loaded)
        XCTAssertFalse(manual.autoMarkRead)
        XCTAssertFalse(manual.shouldAutoMarkRead(offline: false))
        XCTAssertFalse(manual.shouldAutoMarkRead(offline: true))

        defaults.set("invalid", forKey: ReadingSettings.cachedMarkReadKey)
        let fallback = ReadingSettings(defaults: defaults)
        XCTAssertTrue(fallback.autoMarkRead)
        XCTAssertTrue(fallback.shouldAutoMarkRead(offline: true))
    }

    func testDecodesRecentReadingEntriesWithProgress() throws {
        let data = Data("""
        [
          {
            "id": "synthetic-entry-12",
            "feedId": "local:feed:7",
            "feedTitle": "Field Notes",
            "feedUrl": "https://notes.example.org/feed",
            "title": "Making a map of the harbor",
            "displayTitle": "A map of the harbor",
            "excerpt": "A new shore map combines soundings with public records.",
            "timestamp": 1789041600000,
            "read": true,
            "starred": true,
            "readingMinutes": 8,
            "kind": "article",
            "url": "https://notes.example.org/harbor",
            "readingPosition": 0.424,
            "lastReadAt": "2026-09-11T14:30:00.000Z"
          },
          {
            "id": "synthetic-entry-11",
            "feedId": "local:feed:7",
            "feedTitle": "Field Notes",
            "feedUrl": "https://notes.example.org/feed",
            "title": "Tide tables for the harbor",
            "displayTitle": null,
            "excerpt": "The new tables cover both channels.",
            "timestamp": 1789041500000,
            "read": false,
            "starred": false,
            "readingMinutes": 4,
            "readingPosition": 1.0,
            "lastReadAt": "2026-09-11T12:00:00.000Z"
          }
        ]
        """.utf8)
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].id, "synthetic-entry-12")
        XCTAssertEqual(entries[0].headline, "A map of the harbor")
        XCTAssertEqual(entries[0].readingPosition, 0.424)
        XCTAssertEqual(entries[0].lastReadAt, "2026-09-11T14:30:00.000Z")
        XCTAssertEqual(RecentLibrary.progressPercent(for: entries[0]), 42)
        XCTAssertEqual(RecentLibrary.progressPercent(for: entries[1]), 100)

        var unclamped = entries[0]
        unclamped.readingPosition = 1.4
        XCTAssertEqual(RecentLibrary.progressPercent(for: unclamped), 100)
        unclamped.readingPosition = -0.2
        XCTAssertEqual(RecentLibrary.progressPercent(for: unclamped), 0)
        unclamped.readingPosition = nil
        XCTAssertNil(RecentLibrary.progressPercent(for: unclamped))
        unclamped.readingPosition = .nan
        XCTAssertNil(RecentLibrary.progressPercent(for: unclamped))
    }

    @MainActor
    func testStoryRowDisplayIncludesProgressAndRecentModelPreservesSelection() {
        let now = Date(timeIntervalSince1970: 86_400)
        var first = Entry(id: "first", feedId: "notes", feedTitle: "Field Notes",
                          feedUrl: "https://notes.example.org", title: "Harbor chart",
                          displayTitle: nil, excerpt: "Soundings", timestamp: 86_400_000,
                          read: true, starred: false, readingMinutes: 6)
        first.readingPosition = 0.65
        let second = Entry(id: "second", feedId: "notes", feedTitle: "Field Notes",
                           feedUrl: "https://notes.example.org", title: "Tide table",
                           displayTitle: nil, excerpt: "Channels", timestamp: 82_800_000,
                           read: false, starred: false, readingMinutes: 3)

        let dates = StoryRowFormatters.dates(for: first, now: now, grouped: false, timeZone: .gmt)
        let display = StoryRowDisplay(entry: first, dates: dates, icon: nil, selected: false,
                                      showThumbnails: false, progressPercent: 65)
        XCTAssertTrue(display.details.hasPrefix("65% · "))
        XCTAssertTrue(display.accessibilitySummary.contains("65% read"))

        let model = StoryListModel()
        model.setEntries([first, second])
        model.selection = first.id
        model.setEntries([second])
        XCTAssertEqual(model.entries.map(\.id), ["first", "second"])
        XCTAssertEqual(model.selected?.id, "first")

        // Offline snapshot must apply by ID even when rows are reordered.
        var reorderedSecond = second
        reorderedSecond.starred = true
        model.applyOfflineSnapshot([reorderedSecond, first], positions: ["second": 0.85])
        XCTAssertEqual(model.entries.first { $0.id == "first" }?.starred, false)
        XCTAssertEqual(model.entries.first { $0.id == "second" }?.starred, true)
        XCTAssertEqual(model.entries.first { $0.id == "second" }?.readingPosition, 0.85)
    }

    func testReadingPositionsPrefersPendingOverServerSnapshot() {
        var entry = Entry(id: "e1", feedId: "f1", feedTitle: "Notes", feedUrl: "https://notes.example.org",
                          title: "Chart", displayTitle: nil, excerpt: "", timestamp: 1, read: false, starred: false,
                          readingMinutes: 4)
        entry.readingPosition = 0.25
        entry.lastReadAt = "2026-09-11T10:00:00.000Z"

        var positions = ReadingPositions()
        XCTAssertEqual(positions.position(for: entry), 0.25)
        positions.save(0.75, for: "e1", base: "2026-09-11T10:00:00.000Z")
        XCTAssertEqual(positions.position(for: entry), 0.75)
    }
}
