import SwiftUI
import PlexKit

/// One slot in the play queue. The same track can sit in the queue twice,
/// so slots are identified by their own `id`, never by the track.
struct QueueEntry: Identifiable, Hashable, Sendable {
    let id: UUID
    let track: PlexMetadata

    init(_ track: PlexMetadata) {
        self.id = UUID()
        self.track = track
    }
}

enum RepeatMode: CaseIterable, Sendable {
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
        case playNext, addedToQueue
    }

    let id = UUID()
    let kind: Kind

    var title: LocalizedStringKey {
        switch kind {
        case .playNext: "Playing Next"
        case .addedToQueue: "Added to Queue"
        }
    }

    var systemImage: String {
        switch kind {
        case .playNext: "text.insert"
        case .addedToQueue: "text.append"
        }
    }
}
