import Foundation

/// A downloaded (or downloading) track and where its file lives.
public struct DownloadRecord: Codable, Sendable {
    public let track: PlexMetadata
    public let serverID: String
    public let quality: PlaybackQuality
    public var fileName: String?
    public var bytes: Int64
    public let addedAt: Date
}

/// Everything known about downloads, saved as one JSON file.
struct DownloadIndex: Codable, Sendable {
    var completed: [String: DownloadRecord] = [:]
    var pending: [String: DownloadRecord] = [:]
}

/// On-disk layout: `Application Support/Downloads/` with the audio files, `index.json`
/// and `Artwork/`. Excluded from iCloud backups (it can all be downloaded again).
public enum DownloadFiles {
    public static var root: URL {
        URL.applicationSupportDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
    }

    static var indexURL: URL { root.appending(path: "index.json") }
    static var artworkFolder: URL { root.appending(path: "Artwork", directoryHint: .isDirectory) }

    static func prepareFolders() {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: artworkFolder, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static func loadIndex() -> DownloadIndex {
        guard let data = try? Data(contentsOf: indexURL),
              let index = try? JSONDecoder().decode(DownloadIndex.self, from: data) else { return DownloadIndex() }
        return index
    }

    static func save(_ index: DownloadIndex) {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    /// Cheap check used at launch to decide whether offline mode makes sense.
    public static var hasCompletedDownloads: Bool {
        !loadIndex().completed.isEmpty
    }

    /// Where the cover for a Plex artwork path is kept.
    public static func artworkFile(for path: String) -> URL {
        let name = path.replacingOccurrences(of: "/", with: "_")
        return artworkFolder.appending(path: name + ".jpg")
    }

    public static func existingArtworkFile(for path: String?) -> URL? {
        guard let path else { return nil }
        let file = artworkFile(for: path)
        return FileManager.default.fileExists(atPath: file.path()) ? file : nil
    }

    /// Where a finished download is moved before the manager files it away.
    static func stagingFile(for key: String) -> URL {
        root.appending(path: "\(key).partial")
    }
}
