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
    /// The sharpest copy seen of each artwork path, whatever its size: a page opening
    /// on a cover already shown small starts from it while the large one loads.
    private let byPath = NSCache<NSString, Sized>()

    private final class Sized {
        let image: PlatformImage
        let pixels: CGFloat
        init(_ image: PlatformImage, pixels: CGFloat) {
            self.image = image
            self.pixels = pixels
        }
    }

    private init() {
        cache.countLimit = 400
        byPath.countLimit = 400
    }

    func cached(_ url: URL) -> PlatformImage? {
        cache.object(forKey: url as NSURL)
    }

    func anySize(for path: String?) -> PlatformImage? {
        guard let path else { return nil }
        return byPath.object(forKey: path as NSString)?.image
    }

    func remember(_ image: PlatformImage, for path: String?) {
        guard let path else { return }
        #if canImport(UIKit)
        let pixels = image.size.width * image.scale
        #else
        let pixels = image.size.width
        #endif
        if let known = byPath.object(forKey: path as NSString), known.pixels >= pixels { return }
        byPath.setObject(Sized(image, pixels: pixels), forKey: path as NSString)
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
