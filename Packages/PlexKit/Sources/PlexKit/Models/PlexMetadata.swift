import Foundation

/// Plex metadata type numbers, used in `type=` query parameters.
public enum PlexMetadataKind: Int, Sendable {
    case artist = 8
    case album = 9
    case track = 10
    case playlist = 15
}

/// One item from a Plex library: an artist, album, track or playlist.
///
/// Plex returns the same shape for all of them; which fields are filled depends on `type`.
public struct PlexMetadata: Codable, Sendable, Identifiable, Hashable {
    public let ratingKey: String
    public let key: String?
    public let guid: String?
    public let type: String
    public let title: String
    public let titleSort: String?
    public let summary: String?

    /// Track: album. Album: artist.
    public let parentRatingKey: String?
    public let parentTitle: String?
    public let parentThumb: String?
    public let parentIndex: Int?

    /// Track: artist.
    public let grandparentRatingKey: String?
    public let grandparentTitle: String?
    public let grandparentThumb: String?

    /// Track artist when it differs from the album artist.
    public let originalTitle: String?

    public let thumb: String?
    public let art: String?
    /// Playlist mosaic artwork.
    public let composite: String?

    public let index: Int?
    public let year: Int?
    /// Milliseconds.
    public let duration: Int?
    public let addedAt: Int?
    public let lastViewedAt: Int?
    public let viewCount: Int?
    public let leafCount: Int?
    public let childCount: Int?
    public let userRating: Double?
    public let smart: Bool?
    public let media: [PlexMedia]?

    enum CodingKeys: String, CodingKey {
        case ratingKey, key, guid, type, title, titleSort, summary
        case parentRatingKey, parentTitle, parentThumb, parentIndex
        case grandparentRatingKey, grandparentTitle, grandparentThumb
        case originalTitle, thumb, art, composite
        case index, year, duration, addedAt, lastViewedAt, viewCount
        case leafCount, childCount, userRating, smart
        case media = "Media"
    }

    public var id: String { ratingKey }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.ratingKey == rhs.ratingKey }
    public func hash(into hasher: inout Hasher) { hasher.combine(ratingKey) }

    public var kind: PlexMetadataKind? {
        switch type {
        case "artist": .artist
        case "album": .album
        case "track": .track
        case "playlist": .playlist
        default: nil
        }
    }

    /// The best artist name to show for a track or album.
    public var artistName: String? {
        switch kind {
        case .track: originalTitle ?? grandparentTitle
        case .album: parentTitle
        default: nil
        }
    }

    /// The best artwork path for any item (falls back to the album/artist art).
    ///
    /// Tracks prefer the album cover, so every track of an album shares one image
    /// (one download, one cache entry, no flicker when skipping).
    public var artworkPath: String? {
        if kind == .track, let parentThumb { return parentThumb }
        return thumb ?? composite ?? parentThumb ?? grandparentThumb
    }

    public var durationSeconds: TimeInterval? {
        duration.map { TimeInterval($0) / 1000 }
    }

    /// The first playable file of a track.
    public var primaryPart: PlexPart? {
        media?.first?.parts.first
    }
}

public struct PlexMedia: Codable, Sendable, Hashable {
    public let id: Int?
    public let duration: Int?
    public let bitrate: Int?
    public let audioChannels: Int?
    public let audioCodec: String?
    public let container: String?
    public let parts: [PlexPart]

    enum CodingKeys: String, CodingKey {
        case id, duration, bitrate, audioChannels, audioCodec, container
        case parts = "Part"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate)
        audioChannels = try c.decodeIfPresent(Int.self, forKey: .audioChannels)
        audioCodec = try c.decodeIfPresent(String.self, forKey: .audioCodec)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        parts = try c.decodeIfPresent([PlexPart].self, forKey: .parts) ?? []
    }
}

public struct PlexPart: Codable, Sendable, Hashable {
    public let id: Int?
    /// Server path of the file, e.g. `/library/parts/123/1700000000/file.flac`.
    public let key: String?
    public let duration: Int?
    public let file: String?
    public let size: Int64?
    public let container: String?
}
