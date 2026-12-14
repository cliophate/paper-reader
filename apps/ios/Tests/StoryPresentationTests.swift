import Foundation
import XCTest
@testable import Paper

final class StoryPresentationTests: XCTestCase {
    private func story(_ id: String, _ date: Date, title: String = "Chart", feed: String = "Field Notes",
                       feedURL: String = "https://notes.example.org") -> Entry {
        Entry(id: id, feedId: "notes", feedTitle: feed, feedUrl: feedURL, title: title, displayTitle: nil,
              excerpt: "The eastern channel", timestamp: Int64(date.timeIntervalSince1970 * 1000),
              read: false, starred: false, readingMinutes: 4)
    }

    func testCalendarDaysAcrossMidnightAndShortDay() throws {
        let pacific = StoryDay.calendar(in: try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles")))
        let utc = StoryDay.calendar(in: .gmt)
        let midnight = try Date("2026-03-09T07:00:00Z", strategy: .iso8601)
        let before = midnight.addingTimeInterval(-1)
        XCTAssertEqual(StoryDay.heading(before, now: midnight, calendar: pacific), "Yesterday")
        XCTAssertEqual(StoryDay.heading(before, now: midnight, calendar: utc), "Today")
        XCTAssertEqual(StoryDay.heading(midnight.addingTimeInterval(-86400), now: midnight, calendar: pacific), "Saturday")
        let rows = [story("before", before), story("after", midnight)]
        XCTAssertEqual(StoryDay.groups(rows, chronological: true, calendar: pacific, now: midnight).count, 2)
        XCTAssertEqual(StoryDay.groups(rows, chronological: true, calendar: utc, now: midnight).count, 1)
    }

    func testHeadingCutoffsAndYear() throws {
        let calendar = StoryDay.calendar(in: .gmt)
        let now = try Date("2026-12-17T12:00:00Z", strategy: .iso8601)
        func heading(_ days: Int) -> String {
            StoryDay.heading(now.addingTimeInterval(-86400 * Double(days)), now: now, calendar: calendar)
        }
        XCTAssertEqual(heading(0), "Today")
        XCTAssertEqual(heading(1), "Yesterday")
        XCTAssertEqual(heading(6), "Friday")
        XCTAssertEqual(heading(7), "10 December")
        XCTAssertEqual(heading(372), "10 December 2025")
    }

    func testGroupingPreservesOrderIncludingTiesAndSkipsRankedResults() {
        let calendar = StoryDay.calendar(in: .gmt)
        let day = Date(timeIntervalSince1970: 86400)
        let rows = [story("a", day), story("b", day), story("c", day.addingTimeInterval(-1))]
        let newest = StoryDay.groups(rows, chronological: true, calendar: calendar, now: day)
        XCTAssertEqual(newest.compactMap(\.heading), ["Today", "Yesterday"])
        XCTAssertEqual(newest.map { $0.rows.map(\.id) }, [["a", "b"], ["c"]])
        let oldest = StoryDay.groups(Array(rows.reversed()), chronological: true, calendar: calendar, now: day)
        XCTAssertEqual(oldest.compactMap(\.heading), ["Yesterday", "Today"])
        XCTAssertEqual(oldest.map { $0.rows.map(\.id) }, [["c"], ["b", "a"]])
        let ranked = StoryDay.groups(rows, chronological: false, calendar: calendar, now: day)
        XCTAssertEqual(ranked.count, 1)
        XCTAssertNil(ranked.first?.heading)
        XCTAssertEqual(ranked.first?.rows, rows[...])
    }

    @MainActor
    func testRowTimeOmitsReadingDuration() {
        let row = story("a", Date(timeIntervalSince1970: 43200))
        func details(_ age: Double, grouped: Bool = true) -> String {
            StoryRowFormatters.details(row, now: row.date.addingTimeInterval(age), grouped: grouped, timeZone: .gmt)
        }
        XCTAssertEqual(details(420), "7m")
        XCTAssertEqual(details(3599), "59m")
        let time = row.date.formatted(Date.FormatStyle(timeZone: .gmt).hour().minute())
        XCTAssertEqual(details(3600), time)
        XCTAssertEqual(details(86400), time)
        XCTAssertEqual(details(3600, grouped: false), "1h")
    }

    @MainActor
    func testModelRefreshesRowDatesAndHeadingsAtMidnightAndOnZoneChange() throws {
        let midnight = try Date("2026-12-17T00:00:00Z", strategy: .iso8601)
        let entry = story("a", midnight.addingTimeInterval(-120))
        let model = StoryListModel(article: entry)
        model.refreshDates(now: midnight.addingTimeInterval(-60), timeZone: .gmt)
        XCTAssertEqual(model.days.first?.heading, "Today")
        XCTAssertEqual(model.rowDates(for: entry).details, "1m")
        model.refreshDates(now: midnight, timeZone: .gmt)
        XCTAssertEqual(model.days.first?.heading, "Yesterday")
        XCTAssertEqual(model.rowDates(for: entry).details, "2m")
        model.refreshDates(now: midnight.addingTimeInterval(60), timeZone: .gmt)
        XCTAssertEqual(model.rowDates(for: entry).details, "3m")
        model.refreshDates(now: midnight, timeZone: try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles")))
        XCTAssertEqual(model.days.first?.heading, "Today")
        model.applyRead(true, to: [entry.id])
        XCTAssertEqual(model.days.first?.rows.first?.read, true)
    }

    @MainActor
    func testStoryRowEqualityCoversDisplayedInputs() throws {
        let now = Date(timeIntervalSince1970: 86400)
        let base = story("a", now)
        func row(_ entry: Entry, icon: URL? = nil, selected: Bool = false, tick: Date? = nil,
                 grouped: Bool = true, images: Bool = false, zone: TimeZone = .gmt) -> StoryRowDisplay {
            let dates = StoryRowFormatters.dates(for: entry, now: tick ?? now, grouped: grouped, timeZone: zone)
            return StoryRowDisplay(entry: entry, dates: dates, icon: icon, selected: selected, showThumbnails: images)
        }
        let original = row(base)
        XCTAssertEqual(original, row(base))
        XCTAssertNotEqual(original, row(base, icon: URL(string: "https://example.org/icon")))
        XCTAssertNotEqual(original, row(base, selected: true))
        XCTAssertNotEqual(original, row(base, tick: now.addingTimeInterval(60)))
        let earlier = story("a", now.addingTimeInterval(-7200))
        XCTAssertNotEqual(row(earlier), row(earlier, grouped: false))
        XCTAssertNotEqual(row(earlier), row(earlier, zone: try XCTUnwrap(TimeZone(secondsFromGMT: 3600))))
        var illustrated = base
        illustrated.thumbnailUrl = "https://example.org/chart.png"
        XCTAssertEqual(original, row(illustrated))
        let withThumbnail = row(illustrated, images: true)
        XCTAssertNotEqual(original, withThumbnail)
        XCTAssertEqual(withThumbnail.thumbnailURL, illustrated.imageURL)
        illustrated.thumbnailUrl = "https://example.org/new.png"
        XCTAssertNotEqual(withThumbnail, row(illustrated, images: true))
        XCTAssertNotEqual(original, row(story("a", now, title: "Revised")))
        XCTAssertNotEqual(original, row(story("a", now, feed: "Notes")))
        XCTAssertEqual(original, row(story("a", now, feedURL: "https://elsewhere.example.org")))
        XCTAssertNotEqual(original, row(story("a", now.addingTimeInterval(-60))))
        func changed(_ edit: (inout Entry) -> Void) -> StoryRowDisplay {
            var entry = base
            edit(&entry)
            return row(entry)
        }
        XCTAssertNotEqual(original, changed { $0.read = true })
        XCTAssertNotEqual(original, changed { $0.starred = true })
        XCTAssertEqual(original, changed { $0.readingMinutes = 5 })
        XCTAssertNotEqual(original, changed { $0.excerpt = "New excerpt" })
        XCTAssertEqual(original, changed { $0.stateRevision = 42 })
        XCTAssertEqual(original.feedInitial, "F")
        XCTAssertEqual(row(story("a", now, feed: "@harbor")).feedInitial, "H")
        XCTAssertEqual(row(story("a", now, feed: "  ")).feedInitial, "•")
    }
}
