import SwiftUI
#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

/// In-memory cache of decoded artwork, so covers already seen show instantly
/// (no placeholder flash when navigating or skipping tracks).
final class ImageCache {
    static let shared = ImageCache()

    private let cache = NSCache<NSURL, PlatformImage>()
    private var inFlight: [URL: Task<PlatformImage?, Never>] = [:]

    private init() {
        cache.countLimit = 400
    }

    func cached(_ url: URL) -> PlatformImage? {
        cache.object(forKey: url as NSURL)
    }

    /// Loads once per URL: concurrent requests for the same image share one download.
    func image(for url: URL) async -> PlatformImage? {
        if let cached = cached(url) { return cached }
        if let running = inFlight[url] { return await running.value }

        let task = Task { () -> PlatformImage? in
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return await Self.decode(data)
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    /// A local image file (covers saved with downloads), cached like remote ones.
    func image(contentsOf file: URL) async -> PlatformImage? {
        if let cached = cached(file) { return cached }
        guard let data = try? Data(contentsOf: file), let image = await Self.decode(data) else { return nil }
        cache.setObject(image, forKey: file as NSURL)
        return image
    }

    /// Decodes off the main thread so scrolling stays smooth.
    @concurrent
    nonisolated private static func decode(_ data: Data) async -> PlatformImage? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
        #else
        return NSImage(data: data)
        #endif
    }
}
