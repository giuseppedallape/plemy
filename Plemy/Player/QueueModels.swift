import SwiftUI
import PlexKit

/// One slot in the play queue. The same track can sit in the queue twice,
/// so slots are identified by their own `id`, never by the track.
nonisolated struct QueueEntry: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    let track: PlexMetadata

    init(_ track: PlexMetadata) {
        self.id = UUID()
        self.track = track
    }
}

nonisolated enum RepeatMode: CaseIterable, Sendable, Codable {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }

    var systemImage: String {
        self == .one ? "repeat.1" : "repeat"
    }

    var label: LocalizedStringKey {
        switch self {
        case .off: "Repeat Off"
        case .all: "Repeat All"
        case .one: "Repeat One"
        }
    }
}

/// A short confirmation shown after a queue action ("Playing Next", "Added to Queue").
struct QueueNotice: Identifiable, Equatable {
    enum Kind {
        case playNext, addedToQueue, sentToWatch
    }

    let id = UUID()
    let kind: Kind

    var title: LocalizedStringKey {
        switch kind {
        case .playNext: "Playing Next"
        case .addedToQueue: "Added to Queue"
        case .sentToWatch: "Sent to Apple Watch"
        }
    }

    var systemImage: String {
        switch kind {
        case .playNext: "text.insert"
        case .addedToQueue: "text.append"
        case .sentToWatch: "applewatch"
        }
    }
}

/// What's needed to bring the queue back after a relaunch.
nonisolated struct QueueSnapshot: Codable, Sendable {
    let serverID: String
    let entries: [QueueEntry]
    let currentID: UUID
    let position: TimeInterval
    let repeatMode: RepeatMode
    let isShuffled: Bool
    let originalOrder: [QueueEntry]?
}

/// Persists the queue as JSON in Application Support. Reads and writes happen off the main thread.
enum QueueStore {
    nonisolated private static var url: URL {
        URL.applicationSupportDirectory.appending(path: "queue.json")
    }

    @concurrent
    nonisolated static func write(_ snapshot: QueueSnapshot) async {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        } catch {
            // Losing the saved queue is harmless; never interrupt playback for it.
        }
    }

    @concurrent
    nonisolated static func read() async -> QueueSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(QueueSnapshot.self, from: data)
    }

    nonisolated static func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}
