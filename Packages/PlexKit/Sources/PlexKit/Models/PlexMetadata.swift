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
    /// Track: the album's year.
    public let parentYear: Int?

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
    public let studio: String?
    /// Release date, "YYYY-MM-DD".
    public let originallyAvailableAt: String?
    public let genres: [PlexTag]?
    public let media: [PlexMedia]?

    enum CodingKeys: String, CodingKey {
        case ratingKey, key, guid, type, title, titleSort, summary
        case parentRatingKey, parentTitle, parentThumb, parentIndex, parentYear
        case grandparentRatingKey, grandparentTitle, grandparentThumb
        case originalTitle, thumb, art, composite
        case index, year, duration, addedAt, lastViewedAt, viewCount
        case leafCount, childCount, userRating, smart
        case studio, originallyAvailableAt
        case genres = "Genre"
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

    /// Codec, bit depth and sample rate of a track. Bit depth and sample rate are only
    /// present when the item was fetched on its own (`PlexServerClient.metadata(_:)`).
    public var audioQuality: AudioQuality? {
        guard let media = media?.first else { return nil }
        let stream = media.parts.first?.streams.first { $0.streamType == 2 }
        guard let codec = stream?.codec ?? media.audioCodec else { return nil }
        return AudioQuality(codec: codec, bitDepth: stream?.bitDepth, sampleRate: stream?.samplingRate)
    }
}

public struct PlexTag: Codable, Sendable, Hashable {
    public let tag: String
}

/// How a track is encoded, for "Lossless" / "Hi-Res Lossless" badges.
public struct AudioQuality: Sendable, Hashable {
    public let codec: String
    public let bitDepth: Int?
    /// Hz, e.g. 96000.
    public let sampleRate: Int?

    public init(codec: String, bitDepth: Int?, sampleRate: Int?) {
        self.codec = codec
        self.bitDepth = bitDepth
        self.sampleRate = sampleRate
    }

    private static let losslessCodecs: Set<String> = ["flac", "alac", "wav", "aiff", "pcm", "ape", "wavpack", "wv"]

    public var isLossless: Bool {
        Self.losslessCodecs.contains(codec.lowercased())
    }

    /// Lossless above CD quality (more than 16-bit or more than 48 kHz).
    public var isHiRes: Bool {
        isLossless && ((bitDepth ?? 16) > 16 || (sampleRate ?? 44_100) > 48_000)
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
    public let streams: [PlexStream]

    enum CodingKeys: String, CodingKey {
        case id, key, duration, file, size, container
        case streams = "Stream"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        file = try c.decodeIfPresent(String.self, forKey: .file)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        streams = try c.decodeIfPresent([PlexStream].self, forKey: .streams) ?? []
    }
}

/// One stream inside a file. Audio streams have `streamType == 2`.
public struct PlexStream: Codable, Sendable, Hashable {
    public let id: Int?
    /// Lyrics: where to fetch them, e.g. `/library/streams/123`.
    public let key: String?
    /// 1 video, 2 audio, 3 subtitles, 4 lyrics.
    public let streamType: Int?
    /// Lyrics: "lrc" (timed) or "txt".
    public let format: String?
    /// Lyrics: who supplied them (an agent, or a sidecar/embedded file).
    public let provider: String?
    public let codec: String?
    public let channels: Int?
    public let bitDepth: Int?
    public let samplingRate: Int?
    public let bitrate: Int?
    /// Loudness analysis (audio streams, once the server has analysed the track).
    public let loudness: Double?
    public let gain: Double?
    public let albumGain: Double?
    public let peak: Double?
    public let albumPeak: Double?

    enum CodingKeys: String, CodingKey {
        case id, key, streamType, format, provider, codec, channels, bitDepth, samplingRate, bitrate
        case loudness, gain, albumGain, peak, albumPeak
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        streamType = try c.decodeIfPresent(Int.self, forKey: .streamType)
        format = try c.decodeIfPresent(String.self, forKey: .format)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        codec = try c.decodeIfPresent(String.self, forKey: .codec)
        channels = try c.decodeIfPresent(Int.self, forKey: .channels)
        bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth)
        samplingRate = try c.decodeIfPresent(Int.self, forKey: .samplingRate)
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate)
        // Plex sends these as strings ("-6.68").
        func number(_ key: CodingKeys) -> Double? {
            if let value = try? c.decodeIfPresent(Double.self, forKey: key) { return value }
            return (try? c.decodeIfPresent(String.self, forKey: key)).flatMap { $0.flatMap(Double.init) }
        }
        loudness = number(.loudness)
        gain = number(.gain)
        albumGain = number(.albumGain)
        peak = number(.peak)
        albumPeak = number(.albumPeak)
    }
}
