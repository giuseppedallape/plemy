import Foundation
import ImageIO
import PlexKit
import UIKit

// MARK: - Lists

/// Library lists saved on the Watch, so browsing is instant and survives relaunches.
///
/// Policy: the saved copy is always shown first; the server is asked again only when
/// the copy is older than the list's `maxAge` (see `CachePolicy`). Everything lives in
/// Caches, so watchOS can reclaim the space if it runs short; it's all re-downloadable.
nonisolated enum ListCache {
    struct Entry: Sendable {
        let items: [PlexMetadata]
        let age: TimeInterval
    }

    private static var folder: URL {
        URL.cachesDirectory.appending(path: "Lists", directoryHint: .isDirectory)
    }

    private static func file(_ key: String, server: String) -> URL {
        let name = String((server + "_" + key).map { $0.isLetter || $0.isNumber ? $0 : "_" })
        return folder.appending(path: name + ".json")
    }

    @concurrent static func load(_ key: String, server: String) async -> Entry? {
        let url = file(key, server: server)
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([PlexMetadata].self, from: data) else { return nil }
        let saved = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return Entry(items: items, age: Date.now.timeIntervalSince(saved ?? .distantPast))
    }

    @concurrent static func save(_ items: [PlexMetadata], key: String, server: String) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: file(key, server: server), options: .atomic)
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// How long a saved list is trusted before it's refreshed in the background.
enum CachePolicy {
    /// Artists, albums, playlists: new music should show up within the hour.
    static let library: TimeInterval = 60 * 60
    /// An artist's albums.
    static let artist: TimeInterval = 24 * 60 * 60
    /// An album's tracks almost never change.
    static let album: TimeInterval = 7 * 24 * 60 * 60
    /// Playlists are edited often.
    static let playlist: TimeInterval = 10 * 60
}

// MARK: - Artwork

/// Covers sized for the Watch: decoded once, kept in memory while the app runs and on
/// disk across launches. Plex's photo transcoder sends them already small (a few KB),
/// instead of full-size art.
final class ArtworkCache {
    static let shared = ArtworkCache()

    /// Two sizes keep the cache small: list rows and headers.
    static func pixels(for points: CGFloat) -> Int { points <= 48 ? 96 : 200 }

    private let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        return cache
    }()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    nonisolated private static var folder: URL {
        URL.cachesDirectory.appending(path: "Artwork", directoryHint: .isDirectory)
    }

    private static func key(_ path: String, _ pixels: Int) -> String { "\(pixels)_\(path)" }

    func cached(_ path: String?, pixels: Int) -> UIImage? {
        guard let path else { return nil }
        return memory.object(forKey: Self.key(path, pixels) as NSString)
    }

    func image(for path: String, pixels: Int, server: PlexServerClient?) async -> UIImage? {
        let key = Self.key(path, pixels)
        if let image = memory.object(forKey: key as NSString) { return image }
        if let task = inFlight[key] { return await task.value }
        let fileName = String(key.map { $0.isLetter || $0.isNumber ? $0 : "_" }) + ".jpg"
        let task = Task {
            await Self.load(
                file: Self.folder.appending(path: fileName),
                downloaded: DownloadFiles.existingArtworkFile(for: path),
                remote: server?.imageURL(for: path, size: pixels),
                pixels: pixels
            )
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { memory.setObject(image, forKey: key as NSString) }
        return image
    }

    /// Saved thumbnail → cover kept with a download → the server.
    @concurrent private static func load(file: URL, downloaded: URL?, remote: URL?, pixels: Int) async -> UIImage? {
        if let data = try? Data(contentsOf: file), let image = decode(data, pixels: pixels) {
            return image
        }
        if let downloaded, let data = try? Data(contentsOf: downloaded), let image = decode(data, pixels: pixels) {
            return image
        }
        guard let remote,
              let (data, response) = try? await URLSession.shared.data(from: remote),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = decode(data, pixels: pixels) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return image
    }

    /// Downscaled and decoded off the main thread, so scrolling never decodes images.
    nonisolated private static func decode(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func removeAll() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: Self.folder)
    }
}

// MARK: - Letter index

/// A run of items sharing an initial, for the Digital Crown letter index.
struct LetterSection: Identifiable {
    let letter: String
    let items: [PlexMetadata]
    var id: String { letter }

    /// Groups by the sort title (so "The Beatles" sits under B), A–Z then #.
    static func group(_ items: [PlexMetadata]) -> [LetterSection] {
        var order: [String] = []
        var groups: [String: [PlexMetadata]] = [:]
        for item in items {
            let letter = initial(of: item.titleSort ?? item.title)
            if groups[letter] == nil { order.append(letter) }
            groups[letter, default: []].append(item)
        }
        return order
            .sorted { ($0 == "#" ? "~" : $0) < ($1 == "#" ? "~" : $1) }
            .map { LetterSection(letter: $0, items: groups[$0] ?? []) }
    }

    private static func initial(of title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        guard let first = folded.first, first.isASCII, first.isLetter else { return "#" }
        return first.uppercased()
    }
}
