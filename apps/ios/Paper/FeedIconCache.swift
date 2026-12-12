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
    private var requests = [URL: Task<UIImage?, Never>]()

    init() { images.countLimit = 512 }

    func image(at url: URL) async -> UIImage? {
        if let image = images.object(forKey: url as NSURL) { return image }
        if let pending = requests[url] { return await pending.value }
        let task = Task<UIImage?, Never> {
            guard let data = try? await PaperAPI.iconData(at: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 64
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: thumbnail)
        }
        requests[url] = task
        let image = await task.value
        requests[url] = nil
        if let image { images.setObject(image, forKey: url as NSURL) }
        return image
    }
}
