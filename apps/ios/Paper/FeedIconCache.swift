import ImageIO
import UIKit

extension PaperServer {
    func iconURL(_ value: String?) -> URL? {
        guard let value, !value.isEmpty,
              let icon = URL(string: value, relativeTo: url)?.absoluteURL.readerLink,
              icon.scheme?.lowercased() == "https" else { return nil }
        return icon
    }
}

@MainActor
final class FeedIconCache {
    static let shared = FeedIconCache()
    private let images = NSCache<NSURL, UIImage>()
    private let retryAfter = NSCache<NSURL, NSDate>()
    private var requests = [URL: Task<UIImage?, Never>]()
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var waitingHead = 0
    private let fetch: @Sendable (URL) async throws -> Data
    private let now: () -> Date

    init(fetch: @escaping @Sendable (URL) async throws -> Data = PaperAPI.iconData,
         now: @escaping () -> Date = { .now }) {
        self.fetch = fetch
        self.now = now
        images.countLimit = 512
        images.totalCostLimit = 8 * 1024 * 1024
        retryAfter.countLimit = 512
    }

    func cachedImage(at url: URL) -> UIImage? {
        images.object(forKey: url as NSURL)
    }

    func image(at url: URL, online: @escaping @MainActor () -> Bool) async -> UIImage? {
        let key = url as NSURL
        if let image = images.object(forKey: key) { return image }
        guard online(), !Task.isCancelled else { return nil }
        if let date = retryAfter.object(forKey: key), (date as Date) > now() { return nil }
        if let pending = requests[url] { return await pending.value }
        let task = Task<UIImage?, Never> {
            defer { requests[url] = nil }
            await acquireSlot()
            defer { releaseSlot() }
            guard online() else { return nil }
            let image = await Self.thumbnail(at: url, fetch: fetch)
            if let image {
                let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
                images.setObject(image, forKey: key, cost: cost)
            } else if online() {
                retryAfter.setObject(now().addingTimeInterval(300) as NSDate, forKey: key)
            }
            return image
        }
        requests[url] = task
        return await task.value
    }

    private func acquireSlot() async {
        if active < 4 { active += 1 }
        else { await withCheckedContinuation { waiting.append($0) } }
    }

    private func releaseSlot() {
        if waitingHead < waiting.count {
            let next = waiting[waitingHead]
            waitingHead += 1
            if waitingHead == waiting.count {
                waiting.removeAll(keepingCapacity: true)
                waitingHead = 0
            } else if waitingHead >= 16 {
                waiting.removeFirst(waitingHead)
                waitingHead = 0
            }
            next.resume()
        } else {
            active -= 1
        }
    }

    @concurrent
    private nonisolated static func thumbnail(
        at url: URL, fetch: @Sendable (URL) async throws -> Data
    ) async -> UIImage? {
        guard let data = try? await fetch(url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 64
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail)
    }
}
