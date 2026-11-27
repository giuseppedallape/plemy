import Foundation
import Observation
import OSLog

/// Downloads tracks for offline listening. Shared by the iPhone, iPad, Mac and Watch apps.
///
/// Uses a background `URLSession`, so downloads continue while the app is suspended or
/// closed. Each task's `taskDescription` is the track's rating key; the index on disk
/// remembers what was requested, so unfinished downloads are resumed on the next launch.
@MainActor
@Observable
public final class PlexDownloadManager {
    public let sessionIdentifier: String

    public enum State: Equatable, Sendable {
        case downloading(Double)
        case downloaded
    }

    /// One album's worth of downloaded tracks, for the Downloaded screen.
    public struct Album: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let artist: String?
        public let artworkPath: String?
        public let tracks: [PlexMetadata]
    }

    public private(set) var completed: [String: DownloadRecord] = [:]
    public private(set) var pending: [String: DownloadRecord] = [:]
    public private(set) var progress: [String: Double] = [:]
    public private(set) var failedCount = 0

    @ObservationIgnored public private(set) var server: PlexServerClient?
    /// Read at the moment each download is requested.
    @ObservationIgnored private let quality: @MainActor () -> PlaybackQuality
    @ObservationIgnored private let allowsCellular: @MainActor () -> Bool
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let log = Logger(subsystem: "dev.plemy", category: "downloads")

    /// Requested but not started yet, oldest first.
    @ObservationIgnored private var waiting: [String] = []
    /// Started: a URLSession task exists (or is being created).
    @ObservationIgnored private var active: Set<String> = []
    /// Few at a time: each transcoded download is a live transcode on the server.
    private let maxConcurrent = 3

    /// - Parameters:
    ///   - sessionIdentifier: background URLSession identifier, unique per app target.
    ///   - quality: quality for new downloads.
    ///   - allowsCellular: whether downloads may use cellular data.
    public init(
        sessionIdentifier: String,
        quality: @escaping @MainActor () -> PlaybackQuality,
        allowsCellular: @escaping @MainActor () -> Bool = { false }
    ) {
        self.sessionIdentifier = sessionIdentifier
        self.quality = quality
        self.allowsCellular = allowsCellular
        DownloadFiles.prepareFolders()
        let index = DownloadFiles.loadIndex()
        completed = index.completed
        pending = index.pending

        let delegate = DownloadSessionDelegate { @Sendable [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        let configuration = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 3
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// Gives the manager a server to download from and restarts downloads lost when the
    /// app was force-quit (the system drops their tasks).
    public func attach(to server: PlexServerClient) {
        self.server = server
        Task {
            let running = Set(await session.allTasks.compactMap(\.taskDescription))
            active = running.intersection(pending.keys)
            waiting = pending.values
                .filter { !running.contains($0.track.ratingKey) && $0.serverID == server.machineIdentifier }
                .sorted { $0.addedAt < $1.addedAt }
                .map(\.track.ratingKey)
            pump()
        }
    }

    // MARK: Queries

    public var totalBytes: Int64 {
        completed.values.reduce(0) { $0 + $1.bytes }
    }

    public func state(of track: PlexMetadata) -> State? {
        if completed[track.ratingKey] != nil { return .downloaded }
        if pending[track.ratingKey] != nil { return .downloading(progress[track.ratingKey] ?? 0) }
        return nil
    }

    /// For an album or playlist: downloaded when every track is, downloading while any is.
    public func state(of tracks: [PlexMetadata]) -> State? {
        guard !tracks.isEmpty else { return nil }
        let keys = tracks.map(\.ratingKey)
        if keys.allSatisfy({ completed[$0] != nil }) { return .downloaded }
        guard keys.contains(where: { pending[$0] != nil }) else { return nil }
        let total = keys.reduce(0.0) { sum, key in
            sum + (completed[key] != nil ? 1 : (progress[key] ?? 0))
        }
        return .downloading(total / Double(keys.count))
    }

    /// Whether anything belonging to `item` (track, album, artist) is downloaded or downloading.
    public func hasDownloads(for item: PlexMetadata) -> Bool {
        let records = Array(completed.values) + Array(pending.values)
        switch item.kind {
        case .track: return records.contains { $0.track.ratingKey == item.ratingKey }
        case .album: return records.contains { $0.track.parentRatingKey == item.ratingKey }
        case .artist: return records.contains { $0.track.grandparentRatingKey == item.ratingKey }
        default: return false
        }
    }

    /// The downloaded file and the quality it was saved at.
    public func localFile(for track: PlexMetadata) -> (url: URL, quality: PlaybackQuality)? {
        guard let record = completed[track.ratingKey], let url = localURL(for: track) else { return nil }
        return (url, record.quality)
    }

    public func localURL(for track: PlexMetadata) -> URL? {
        guard let name = completed[track.ratingKey]?.fileName else { return nil }
        let url = DownloadFiles.root.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path()) ? url : nil
    }

    /// Downloaded tracks grouped by album, sorted by artist then title.
    public var albums: [Album] {
        Dictionary(grouping: completed.values.map(\.track)) { $0.parentRatingKey ?? $0.ratingKey }
            .map { key, tracks in
                let sorted = tracks.sorted {
                    ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0)
                }
                let first = sorted[0]
                return Album(
                    id: key,
                    title: first.parentTitle ?? first.title,
                    artist: first.grandparentTitle,
                    artworkPath: first.artworkPath,
                    tracks: sorted
                )
            }
            .sorted { ($0.artist ?? "", $0.title) < ($1.artist ?? "", $1.title) }
    }

    // MARK: Actions

    public func download(_ tracks: [PlexMetadata]) {
        guard let server else { return }
        let quality = quality()
        var added: [PlexMetadata] = []
        for track in tracks where completed[track.ratingKey] == nil && pending[track.ratingKey] == nil {
            let record = DownloadRecord(track: track, serverID: server.machineIdentifier, quality: quality,
                                        fileName: nil, bytes: 0, addedAt: .now)
            pending[track.ratingKey] = record
            progress[track.ratingKey] = 0
            waiting.append(track.ratingKey)
            added.append(track)
        }
        guard !added.isEmpty else { return }
        pump()
        saveIndex()
        saveArtwork(for: added)
    }

    public func remove(_ tracks: [PlexMetadata]) {
        let keys = Set(tracks.map(\.ratingKey))
        cancelTasks(for: keys)
        waiting.removeAll { keys.contains($0) }
        active.subtract(keys)
        for key in keys {
            if let name = completed.removeValue(forKey: key)?.fileName {
                try? FileManager.default.removeItem(at: DownloadFiles.root.appending(path: name))
            }
            pending.removeValue(forKey: key)
            progress.removeValue(forKey: key)
        }
        saveIndex()
    }

    public func removeAll() {
        cancelTasks(for: nil)
        waiting = []
        active = []
        completed = [:]
        pending = [:]
        progress = [:]
        failedCount = 0
        try? FileManager.default.removeItem(at: DownloadFiles.root)
        DownloadFiles.prepareFolders()
        saveIndex()
    }

    // MARK: Engine

    /// Starts waiting downloads while there is room.
    private func pump() {
        while active.count < maxConcurrent, !waiting.isEmpty {
            let key = waiting.removeFirst()
            guard let record = pending[key] else { continue }
            active.insert(key)
            Task { await start(record) }
        }
    }

    private func start(_ record: DownloadRecord) async {
        let key = record.track.ratingKey
        guard let server,
              let url = server.streamURL(for: record.track, quality: record.quality, protocol: .http) else {
            handle(.failed(key: key, reason: "No URL"))
            return
        }
        if record.quality != .original {
            await server.prepareTranscode(url)
        }
        // Removed while the decision request was in flight.
        guard pending[key] != nil, active.contains(key) else { return }
        var request = URLRequest(url: url)
        request.allowsCellularAccess = allowsCellular()
        let task = session.downloadTask(with: request)
        task.taskDescription = record.track.ratingKey
        if let size = expectedBytes(for: record) {
            task.countOfBytesClientExpectsToReceive = size
        }
        task.resume()
    }

    private func expectedBytes(for record: DownloadRecord) -> Int64? {
        if record.quality == .original { return record.track.primaryPart?.size }
        return record.quality.estimatedBytes(duration: record.track.durationSeconds ?? 0)
    }

    private func handle(_ event: DownloadSessionDelegate.Event) {
        switch event {
        case let .progress(key, written, expected):
            guard let record = pending[key] else { return }
            // Transcoded files don't announce their size: estimate from duration and bitrate.
            let total = expected > 0 ? expected : (expectedBytes(for: record) ?? 0)
            guard total > 0 else { return }
            progress[key] = min(Double(written) / Double(total), 0.99)

        case let .finished(key, file, bytes):
            guard var record = pending.removeValue(forKey: key) else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            let fileExtension = record.quality == .original ? (record.track.primaryPart?.container ?? "audio") : "mp3"
            let name = "\(key).\(fileExtension)"
            let destination = DownloadFiles.root.appending(path: name)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: file, to: destination)
                record.fileName = name
                record.bytes = bytes
                completed[key] = record
            } catch {
                log.error("Could not store download \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
                failedCount += 1
            }
            progress.removeValue(forKey: key)
            active.remove(key)
            pump()
            saveIndex()

        case let .failed(key, reason):
            guard pending.removeValue(forKey: key) != nil else { return }
            log.error("Download \(key, privacy: .public) failed: \(reason, privacy: .public)")
            progress.removeValue(forKey: key)
            failedCount += 1
            active.remove(key)
            pump()
            saveIndex()
        }
    }

    private func cancelTasks(for keys: Set<String>?) {
        Task {
            for task in await session.allTasks {
                guard let key = task.taskDescription else { continue }
                if keys == nil || keys!.contains(key) { task.cancel() }
            }
        }
    }

    private func saveIndex() {
        let index = DownloadIndex(completed: completed, pending: pending)
        Task.detached(priority: .utility) { DownloadFiles.save(index) }
    }

    /// Covers are saved next to the music so the Downloaded screen works offline.
    private func saveArtwork(for tracks: [PlexMetadata]) {
        guard let server else { return }
        let paths = Set(tracks.compactMap(\.artworkPath))
            .filter { DownloadFiles.existingArtworkFile(for: $0) == nil }
        for path in paths {
            guard let url = server.imageURL(for: path, size: 600) else { continue }
            Task.detached(priority: .utility) {
                guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
                try? data.write(to: DownloadFiles.artworkFile(for: path), options: .atomic)
            }
        }
    }
}

/// Receives background session callbacks on URLSession's queue and forwards them.
final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    enum Event: Sendable {
        case progress(key: String, written: Int64, expected: Int64)
        case finished(key: String, file: URL, bytes: Int64)
        case failed(key: String, reason: String)
    }

    private let onEvent: @Sendable (Event) -> Void

    init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            onEvent(.failed(key: key, reason: "HTTP \(status)"))
            return
        }
        // The temporary file is deleted when this method returns: move it now.
        let staging = DownloadFiles.stagingFile(for: key)
        try? FileManager.default.removeItem(at: staging)
        do {
            try FileManager.default.moveItem(at: location, to: staging)
            let size = (try? staging.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            onEvent(.finished(key: key, file: staging, bytes: size))
        } catch {
            onEvent(.failed(key: key, reason: error.localizedDescription))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let key = downloadTask.taskDescription else { return }
        onEvent(.progress(key: key, written: totalBytesWritten, expected: totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let key = task.taskDescription else { return }
        if (error as? URLError)?.code == .cancelled { return }
        onEvent(.failed(key: key, reason: error.localizedDescription))
    }
}
