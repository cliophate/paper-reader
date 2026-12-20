import Foundation
import XCTest
@testable import Paper

final class PulseTests: XCTestCase {
    func testDecodesPulseFixtureAndRoundTripsJSON() throws {
        let payload = try fixture("pulse", as: PulsePayload.self)
        XCTAssertEqual(payload.revision, "pulse-rev-1")
        XCTAssertTrue(payload.status.enabled)
        XCTAssertFalse(payload.status.running)
        XCTAssertFalse(payload.status.failed)
        XCTAssertEqual(payload.useStoryChoicesInBriefings, true)
        XCTAssertEqual(payload.collections.count, 5)
        XCTAssertEqual(payload.storyChoices?.count, 3)
        XCTAssertEqual(payload.collectionAliases?.count, 1)

        let harbor = try XCTUnwrap(payload.collections.first)
        XCTAssertEqual(harbor.id, "collection-harbor-chart")
        XCTAssertTrue(harbor.isFollowed)
        XCTAssertEqual(harbor.catchUp?.latest.count, 1)
        XCTAssertEqual(harbor.catchUp?.background.count, 1)
        XCTAssertEqual(harbor.sources.first?.development, "Adds new depth readings along West Pier.")

        let encoded = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(PulsePayload.self, from: encoded)
        XCTAssertEqual(decoded, payload)
    }

    func testStoryChoiceCoding() throws {
        let choices: [(StoryChoice, String)] = [
            (.follow, #"{"kind":"follow"}"#),
            (.mute, #"{"kind":"mute"}"#),
            (.snooze(until: 1790000000000), #"{"kind":"snooze","until":1790000000000}"#),
        ]

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()

        for (choice, expected) in choices {
            let decoded = try decoder.decode(StoryChoice.self, from: Data(expected.utf8))
            XCTAssertEqual(decoded, choice)
            let encoded = try encoder.encode(choice)
            let roundTripped = try decoder.decode(StoryChoice.self, from: encoded)
            XCTAssertEqual(roundTripped, choice)
            XCTAssertEqual(String(decoding: encoded, as: UTF8.self), expected)
        }

        XCTAssertThrowsError(try decoder.decode(StoryChoice.self, from: Data(#"{"kind":"unknown"}"#.utf8)))
        XCTAssertThrowsError(try decoder.decode(StoryChoice.self, from: Data(#"{"kind":"snooze"}"#.utf8)))
    }

    func testCoverageFeedbackAndCollectionAnswerDecoding() throws {
        let feedbackJSON = """
        {"id":"fb-1","action":"not_same","clusterId":"collection-harbor-chart","entryId":"synthetic-entry-12","targetClusterId":"","createdAt":"2026-09-11T06:00:00.000Z"}
        """
        let feedback = try JSONDecoder().decode(CoverageFeedback.self, from: Data(feedbackJSON.utf8))
        XCTAssertEqual(feedback.id, "fb-1")
        XCTAssertEqual(feedback.action, .notSame)
        XCTAssertEqual(feedback.clusterId, "collection-harbor-chart")
        XCTAssertEqual(feedback.entryId, "synthetic-entry-12")

        let answerJSON = """
        {"text":"The survey adds soundings near West Pier.","entryIds":["synthetic-entry-12","synthetic-entry-15"]}
        """
        let answer = try JSONDecoder().decode(CollectionAnswer.self, from: Data(answerJSON.utf8))
        XCTAssertEqual(answer.text, "The survey adds soundings near West Pier.")
        XCTAssertEqual(answer.entryIds, ["synthetic-entry-12", "synthetic-entry-15"])
    }

    func testSectionClassificationAndPartitioning() throws {
        let payload = try fixture("pulse", as: PulsePayload.self)
        let byID = Dictionary(uniqueKeysWithValues: payload.collections.map { ($0.id, $0) })

        XCTAssertEqual(PulseRules.collectionSection(try XCTUnwrap(byID["collection-harbor-chart"])), .active)
        XCTAssertEqual(PulseRules.collectionSection(try XCTUnwrap(byID["collection-channel-dredging"])), .active)
        XCTAssertEqual(PulseRules.collectionSection(try XCTUnwrap(byID["collection-lighthouse-repair"])), .quiet)
        XCTAssertEqual(PulseRules.collectionSection(try XCTUnwrap(byID["collection-pier-notice"])), .small)
        XCTAssertEqual(PulseRules.collectionSection(try XCTUnwrap(byID["collection-winter-buoys"])), .archived)

        // Followed stories stay in Active even when archived or small.
        let followedArchived = makeCollection(id: "followed-archived", followed: true, active: false, archived: true,
                                              articleCount: 1, publicationCount: 1, unreadCount: 1)
        XCTAssertEqual(PulseRules.collectionSection(followedArchived), .active)

        // Fewer than 2 publications with >= 3 articles is still small.
        let singlePub = makeCollection(id: "single-pub", active: true, articleCount: 4, publicationCount: 1, unreadCount: 2)
        XCTAssertEqual(PulseRules.collectionSection(singlePub), .small)

        let partitioned = PulseRules.partition(payload.collections)
        XCTAssertEqual(partitioned.following.map(\.id), ["collection-harbor-chart"])
        XCTAssertEqual(partitioned.active.map(\.id), ["collection-channel-dredging"])
        XCTAssertEqual(partitioned.quiet.map(\.id), ["collection-lighthouse-repair"])
        XCTAssertEqual(partitioned.small.map(\.id), ["collection-pier-notice"])
        XCTAssertEqual(partitioned.archived.map(\.id), ["collection-winter-buoys"])
        // Unread includes active (followed and unfollowed) and quiet collections with unreadCount > 0, never small/archived.
        XCTAssertEqual(
            partitioned.unread.map(\.id),
            ["collection-harbor-chart", "collection-channel-dredging", "collection-lighthouse-repair"]
        )
    }

    func testActiveVisibleCapAndShowAllSplitting() {
        let followed = (1...2).map { index in
            makeCollection(id: "followed-\(index)", followed: true, active: true, articleCount: 4, publicationCount: 2)
        }
        let active = (1...30).map { index in
            makeCollection(id: "active-\(index)", followed: false, active: true, articleCount: 4, publicationCount: 2)
        }
        let quiet = (1...28).map { index in
            makeCollection(id: "quiet-\(index)", followed: false, active: false, articleCount: 4, publicationCount: 2)
        }
        let partitioned = PulseRules.partition(followed + active + quiet)

        XCTAssertEqual(partitioned.pinned(in: .active).map(\.id), ["followed-1", "followed-2"])
        XCTAssertTrue(partitioned.pinned(in: .quiet).isEmpty)

        let capped = partitioned.visibleCollections(in: .active, showAllActive: false, selectedID: nil)
        XCTAssertEqual(capped.visible.count, PulseRules.activeVisible)
        XCTAssertEqual(capped.hiddenCount, 5)

        let selectedBeyondCap = partitioned.visibleCollections(in: .active, showAllActive: false, selectedID: "active-28")
        XCTAssertEqual(selectedBeyondCap.visible.count, 28)
        XCTAssertEqual(selectedBeyondCap.hiddenCount, 2)

        let expanded = partitioned.visibleCollections(in: .active, showAllActive: true, selectedID: nil)
        XCTAssertEqual(expanded.visible.count, 30)
        XCTAssertEqual(expanded.hiddenCount, 0)

        let quietVisible = partitioned.visibleCollections(in: .quiet, showAllActive: false, selectedID: nil)
        XCTAssertEqual(quietVisible.visible.count, 28)
        XCTAssertEqual(quietVisible.hiddenCount, 0)
    }

    func testPaperPulseLinkParsingAndResolution() throws {
        let server = try PaperServer("https://paper.example.org")
        let payload = try fixture("pulse", as: PulsePayload.self)

        let briefingURL = try XCTUnwrap(URL(string: "https://paper.example.org/pulse?collection=collection-harbor-chart&filter=new"))
        let briefingLink = try XCTUnwrap(PaperPulseLink(briefingURL, server: server))
        XCTAssertEqual(briefingLink.collectionID, "collection-harbor-chart")
        XCTAssertNil(briefingLink.linkNumber)
        XCTAssertEqual(briefingLink.filter, .new)
        XCTAssertEqual(payload.resolvedCollection(for: briefingLink)?.id, "collection-harbor-chart")

        let queryURL = try XCTUnwrap(URL(string: "https://paper.example.org/?view=pulse&collection=collection-old-chart&filter=unread"))
        let queryLink = try XCTUnwrap(PaperPulseLink(queryURL, server: server))
        XCTAssertEqual(queryLink.collectionID, "collection-old-chart")
        XCTAssertEqual(queryLink.filter, .unread)
        XCTAssertEqual(payload.resolvedCollection(for: queryLink)?.id, "collection-harbor-chart")

        let numberURL = try XCTUnwrap(URL(string: "HTTPS://paper.example.org:443/collection/101"))
        let numberLink = try XCTUnwrap(PaperPulseLink(numberURL, server: server))
        XCTAssertNil(numberLink.collectionID)
        XCTAssertEqual(numberLink.linkNumber, 101)
        XCTAssertNil(numberLink.filter)
        XCTAssertEqual(payload.resolvedCollection(for: numberLink)?.id, "collection-harbor-chart")

        XCTAssertNil(PaperPulseLink(try XCTUnwrap(URL(string: "https://paper.example.org/pulse")), server: server))
        XCTAssertNil(PaperPulseLink(try XCTUnwrap(URL(string: "https://paper.example.org:8443/pulse?collection=collection-harbor-chart")), server: server))
        XCTAssertNil(PaperPulseLink(try XCTUnwrap(URL(string: "https://other.example.org/pulse?collection=collection-harbor-chart")), server: server))
        XCTAssertNil(PaperPulseLink(try XCTUnwrap(URL(string: "https://paper.example.org/collection/102/a/12")), server: server))
    }

    @MainActor
    func testBriefingPulseLinkRoundTripsIntoPaperPulseLink() throws {
        let server = try PaperServer("https://paper.example.org")
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "briefing-morning", withExtension: "json"))
        let raw = try String(contentsOf: url, encoding: .utf8)
        let withCollection = raw.replacingOccurrences(
            of: #""headline": "A new chart for the harbor","#,
            with: #""collectionId": "collection-harbor-chart", "headline": "A new chart for the harbor","#
        )
        let detail = try JSONDecoder().decode(BriefingDetail.self, from: Data(withCollection.utf8))
        let document = detail.document(server: server)
        XCTAssertTrue(document.body.contains("Follow this story in Pulse"))

        let expectedURL = try server.endpoint("/pulse", query: [
            URLQueryItem(name: "collection", value: "collection-harbor-chart"),
            URLQueryItem(name: "filter", value: "new"),
        ])
        let escaped = ReaderTemplate.escape(expectedURL.absoluteString)
        XCTAssertTrue(document.body.contains("href=\"\(escaped)\""))
        let parsed = try XCTUnwrap(PaperPulseLink(expectedURL, server: server))
        XCTAssertEqual(parsed, PaperPulseLink(collectionID: "collection-harbor-chart", filter: .new))
    }

    func testVisitAcknowledgementUpdatesNewStateAndSeenThrough() throws {
        let payload = try fixture("pulse", as: PulsePayload.self)
        let dredging = try XCTUnwrap(payload.collection(for: "collection-channel-dredging"))
        XCTAssertEqual(dredging.seenThrough, 0)
        XCTAssertEqual(dredging.newCount, 2)

        let partial = dredging.acknowledgingVisit(through: 2)
        XCTAssertEqual(partial.seenThrough, 2)
        XCTAssertEqual(partial.newCount, 1)
        XCTAssertEqual(partial.sources.filter(\.isNew).map(\.id), ["synthetic-entry-21"])

        // Older sequence never regresses seenThrough.
        let older = partial.acknowledgingVisit(through: 1)
        XCTAssertEqual(older.seenThrough, 2)
        XCTAssertEqual(older.newCount, 1)

        let updatedPayload = payload.acknowledgingVisit(collectionID: "collection-channel-dredging", sequence: 3)
        let full = try XCTUnwrap(updatedPayload.collection(for: "collection-channel-dredging"))
        XCTAssertEqual(full.seenThrough, 3)
        XCTAssertEqual(full.newCount, 0)
        XCTAssertTrue(full.sources.allSatisfy { !$0.isNew })
    }

    func testMarkingReadAndArticleFilteringAndCatchUpVisibility() throws {
        let payload = try fixture("pulse", as: PulsePayload.self)
        let harbor = try XCTUnwrap(payload.collection(for: "collection-harbor-chart"))

        XCTAssertEqual(harbor.filteredSources(.all).map(\.id), ["synthetic-entry-12", "synthetic-entry-15", "synthetic-entry-11"])
        XCTAssertEqual(harbor.filteredSources(.new).map(\.id), ["synthetic-entry-12"])
        XCTAssertEqual(harbor.filteredSources(.unread).map(\.id), ["synthetic-entry-12", "synthetic-entry-15"])
        XCTAssertEqual(harbor.filteredSources(.read).map(\.id), ["synthetic-entry-11"])
        XCTAssertEqual(harbor.filteredSources(.read, including: "synthetic-entry-12").map(\.id), ["synthetic-entry-12", "synthetic-entry-11"])

        let enabledCatchUp = harbor.visibleCatchUp(summariesEnabled: true)
        XCTAssertEqual(enabledCatchUp.latest.count, 1)
        XCTAssertEqual(enabledCatchUp.background.count, 1)

        let disabledCatchUp = harbor.visibleCatchUp(summariesEnabled: false)
        XCTAssertTrue(disabledCatchUp.latest.isEmpty)
        XCTAssertTrue(disabledCatchUp.background.isEmpty)

        // Marking the only new article read clears unread/new counts and hides latest summary line citing it.
        let marked = harbor.markingRead(["synthetic-entry-12"])
        XCTAssertEqual(marked.unreadCount, 1)
        XCTAssertEqual(marked.newCount, 0)
        XCTAssertTrue(marked.filteredSources(.new).isEmpty)
        XCTAssertEqual(marked.filteredSources(.unread).map(\.id), ["synthetic-entry-15"])
        let afterReadCatchUp = marked.visibleCatchUp(summariesEnabled: true)
        XCTAssertTrue(afterReadCatchUp.latest.isEmpty)
        XCTAssertEqual(afterReadCatchUp.background.count, 1)
    }

    func testSnoozePresetDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 11, hour: 14, minute: 30)))

        let tomorrow = PulseRules.snoozeDate(for: .tomorrow, now: now, calendar: calendar)
        let tomorrowParts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: tomorrow)
        XCTAssertEqual(tomorrowParts.day, 12)
        XCTAssertEqual(tomorrowParts.hour, 8)
        XCTAssertEqual(tomorrowParts.minute, 0)

        let week = PulseRules.snoozeDate(for: .week, now: now, calendar: calendar)
        let weekParts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: week)
        XCTAssertEqual(weekParts.day, 18)
        XCTAssertEqual(weekParts.hour, 8)
        XCTAssertEqual(weekParts.minute, 0)
    }

    @MainActor
    func testOfflinePulsePersistenceAndClear() async throws {
        let directory = URL.temporaryDirectory.appending(path: "Paper pulse test \(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        await offline.open()

        let payload = try fixture("pulse", as: PulsePayload.self)
        await offline.savePulse(payload)
        let cached: PulsePayload? = await offline.libraryFeature("pulse-library")
        XCTAssertEqual(cached, payload)

        await offline.clear()
        let cleared: PulsePayload? = await offline.libraryFeature("pulse-library")
        XCTAssertNil(cleared)
    }

    private func makeCollection(
        id: String,
        followed: Bool = false,
        active: Bool = true,
        archived: Bool = false,
        articleCount: Int = 3,
        publicationCount: Int = 2,
        unreadCount: Int = 1
    ) -> PulseCollection {
        PulseCollection(
            followed: followed,
            id: id,
            headline: "Headline \(id)",
            scope: "Scope \(id)",
            createdAt: "2026-09-10T08:00:00.000Z",
            updatedAt: "2026-09-11T05:00:00.000Z",
            revision: 1,
            seenThrough: 0,
            newCount: unreadCount,
            unreadCount: unreadCount,
            publicationCount: publicationCount,
            articleCount: articleCount,
            latestPublishedAt: "2026-09-11T05:00:00.000Z",
            recentArticleCount: active ? articleCount : 0,
            recentPublicationCount: active ? publicationCount : 0,
            active: active,
            archived: archived,
            quiet: !active && !archived,
            sources: []
        )
    }

    private func fixture<Value: Decodable>(_ name: String, as type: Value.Type) throws -> Value {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}
