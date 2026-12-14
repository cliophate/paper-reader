import UIKit
import XCTest
@testable import Paper

private actor IconRequests {
    private(set) var count = 0
    private(set) var peak = 0
    private var active = 0

    func fetch(_ url: URL) async throws -> Data {
        count += 1
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(10))
        throw PaperError.unreachable
    }
}

final class FeedIconTests: XCTestCase {
    @MainActor
    func testOfflineThumbnailsRequireAnExistingCacheEntry() async throws {
        let data = try XCTUnwrap(UIImage(systemName: "map.fill")?.withTintColor(.systemTeal, renderingMode: .alwaysOriginal).pngData())
        let cache = FeedIconCache(fetch: { _ in data })
        let url = try XCTUnwrap(URL(string: "https://notes.example.org/chart.png"))
        let missing = await cache.image(at: url, online: { false })
        XCTAssertNil(missing)
        XCTAssertNil(cache.cachedImage(at: url))
        let downloaded = await cache.image(at: url, online: { true })
        XCTAssertNotNil(downloaded)
        XCTAssertTrue(cache.cachedImage(at: url) === downloaded)
        let cached = await cache.image(at: url, online: { false })
        XCTAssertTrue(cached === downloaded)
    }

    @MainActor
    func testOfflineAndNegativeCacheExpiry() async throws {
        let requests = IconRequests()
        var now = Date.now
        let cache = FeedIconCache(fetch: { try await requests.fetch($0) }, now: { now })
        let url = try XCTUnwrap(URL(string: "https://icons.example.org/missing.png"))
        _ = await cache.image(at: url, online: { false })
        let offline = await requests.count
        XCTAssertEqual(offline, 0)
        _ = await cache.image(at: url, online: { true })
        now.addTimeInterval(299)
        _ = await cache.image(at: url, online: { true })
        let failed = await requests.count
        XCTAssertEqual(failed, 1)
        now.addTimeInterval(2)
        _ = await cache.image(at: url, online: { true })
        let retried = await requests.count
        XCTAssertEqual(retried, 2)
    }

    @MainActor
    func testConcurrentRowsShareRequestsAndRespectTheGlobalLimit() async throws {
        let requests = IconRequests()
        let cache = FeedIconCache(fetch: { try await requests.fetch($0) })
        let base = try XCTUnwrap(URL(string: "https://icons.example.org"))
        let tasks = (0..<24).map { index in
            Task { @MainActor in
                _ = await cache.image(at: base.appending(path: "\(index % 12).png"), online: { true })
            }
        }
        for task in tasks { await task.value }
        let count = await requests.count
        let peak = await requests.peak
        XCTAssertEqual(count, 12)
        XCTAssertLessThanOrEqual(peak, 4)
    }
}
