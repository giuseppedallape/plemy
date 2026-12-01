import Foundation

/// Talks to one Plex Media Server over a resolved connection.
public struct PlexServerClient: Sendable {
    public let name: String
    public let machineIdentifier: String
    public let baseURL: URL
    public let client: PlexClientInfo
    private let token: String
    private let http: HTTPClient

    public init(
        name: String,
        machineIdentifier: String,
        baseURL: URL,
        token: String,
        client: PlexClientInfo,
        session: URLSession = .shared
    ) {
        self.name = name
        self.machineIdentifier = machineIdentifier
        self.baseURL = baseURL
        self.token = token
        self.client = client
        self.http = HTTPClient(session: session)
    }

    public init(resource: PlexResource, connection: PlexConnection, accountToken: String, client: PlexClientInfo) throws {
        guard let url = connection.url else { throw PlexError.invalidURL }
        self.init(
            name: resource.name,
            machineIdentifier: resource.clientIdentifier,
            baseURL: url,
            token: resource.accessToken ?? accountToken,
            client: client
        )
    }

    // MARK: Requests

    private func url(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw PlexError.invalidURL
        }
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw PlexError.invalidURL }
        return url
    }

    func container(_ path: String, query: [URLQueryItem] = []) async throws -> MediaContainer {
        let request = HTTPClient.request(try url(path, query: query), headers: client.headers(token: token))
        return try await http.decode(MediaContainerResponse.self, from: request).mediaContainer
    }

    private static func page(start: Int, size: Int?) -> [URLQueryItem] {
        guard let size else { return [] }
        return [
            URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
            URLQueryItem(name: "X-Plex-Container-Size", value: String(size)),
        ]
    }

    // MARK: Library

    public func musicSections() async throws -> [PlexLibrarySection] {
        try await container("/library/sections").directories.filter(\.isMusic)
    }

    public func artists(in section: PlexLibrarySection, sort: String = "titleSort", limit: Int? = nil) async throws -> [PlexMetadata] {
        try await container("/library/sections/\(section.key)/all", query: [
            URLQueryItem(name: "type", value: String(PlexMetadataKind.artist.rawValue)),
            URLQueryItem(name: "sort", value: sort),
        ] + Self.page(start: 0, size: limit)).metadata
    }

    /// Most played artists first (only those played at least once).
    public func topArtists(in section: PlexLibrarySection, limit: Int = 15) async throws -> [PlexMetadata] {
        try await container("/library/sections/\(section.key)/all", query: [
            URLQueryItem(name: "type", value: String(PlexMetadataKind.artist.rawValue)),
            URLQueryItem(name: "viewCount>>", value: "0"),
            URLQueryItem(name: "sort", value: "viewCount:desc"),
        ] + Self.page(start: 0, size: limit)).metadata
    }

    /// Five-star tracks (Plemy's favourites), most recently starred first.
    public func favoriteTracks(in section: PlexLibrarySection, limit: Int = 40) async throws -> [PlexMetadata] {
        try await container("/library/sections/\(section.key)/all", query: [
            URLQueryItem(name: "type", value: String(PlexMetadataKind.track.rawValue)),
            URLQueryItem(name: "userRating>>", value: "9"),
            URLQueryItem(name: "sort", value: "lastRatedAt:desc"),
        ] + Self.page(start: 0, size: limit)).metadata
    }

    /// Albums played before but not for the longest time.
    public func rediscoverAlbums(in section: PlexLibrarySection, limit: Int = 20) async throws -> [PlexMetadata] {
        try await container("/library/sections/\(section.key)/all", query: [
            URLQueryItem(name: "type", value: String(PlexMetadataKind.album.rawValue)),
            URLQueryItem(name: "viewCount>>", value: "0"),
            URLQueryItem(name: "sort", value: "lastViewedAt:asc"),
        ] + Self.page(start: 0, size: limit)).metadata
    }

    public func albums(
        in section: PlexLibrarySection,
        sort: String = "titleSort",
        start: Int = 0,
        limit: Int? = nil
    ) async throws -> [PlexMetadata] {
        try await container("/library/sections/\(section.key)/all", query: [
            URLQueryItem(name: "type", value: String(PlexMetadataKind.album.rawValue)),
            URLQueryItem(name: "sort", value: sort),
        ] + Self.page(start: start, size: limit)).metadata
    }

    public func recentlyAddedAlbums(in section: PlexLibrarySection, limit: Int = 30) async throws -> [PlexMetadata] {
        try await albums(in: section, sort: "addedAt:desc", limit: limit)
    }

    public func recentlyPlayedAlbums(in section: PlexLibrarySection, limit: Int = 30) async throws -> [PlexMetadata] {
        try await albums(in: section, sort: "lastViewedAt:desc", limit: limit)
            .filter { $0.lastViewedAt != nil }
    }

    public func tracks(in section: PlexLibrarySection, start: Int = 0, limit: Int? = nil) async throws -> [PlexMetadata] {
        try await container("/library/sections/\(section.key)/all", query: [
            URLQueryItem(name: "type", value: String(PlexMetadataKind.track.rawValue)),
            URLQueryItem(name: "sort", value: "titleSort"),
        ] + Self.page(start: start, size: limit)).metadata
    }

    /// An artist's most listened tracks (Plex ranks them by Last.fm listeners), one per title.
    /// Empty when the server has no popularity data.
    public func popularTracks(of artistKey: String, in section: PlexLibrarySection, limit: Int = 10) async throws -> [PlexMetadata] {
        try await container("/library/sections/\(section.key)/all", query: [
            URLQueryItem(name: "type", value: String(PlexMetadataKind.track.rawValue)),
            URLQueryItem(name: "artist.id", value: artistKey),
            URLQueryItem(name: "group", value: "title"),
            URLQueryItem(name: "ratingCount>", value: "1"),
            URLQueryItem(name: "sort", value: "ratingCount:desc"),
        ] + Self.page(start: 0, size: limit)).metadata
    }

    /// Albums of an artist, or tracks of an album.
    public func children(of ratingKey: String) async throws -> [PlexMetadata] {
        try await container("/library/metadata/\(ratingKey)/children").metadata
    }

    /// Every track under an artist or album.
    public func allTracks(of ratingKey: String) async throws -> [PlexMetadata] {
        try await container("/library/metadata/\(ratingKey)/allLeaves").metadata
    }

    /// Several items in one request (Plex accepts comma-separated rating keys).
    public func metadata(ratingKeys: [String]) async throws -> [PlexMetadata] {
        guard !ratingKeys.isEmpty else { return [] }
        var items: [PlexMetadata] = []
        // Keep URLs short: batches of 50.
        for start in stride(from: 0, to: ratingKeys.count, by: 50) {
            let batch = ratingKeys[start..<min(start + 50, ratingKeys.count)]
            items += try await container("/library/metadata/\(batch.joined(separator: ","))").metadata
        }
        return items
    }

    public func metadata(_ ratingKey: String) async throws -> PlexMetadata? {
        try await container("/library/metadata/\(ratingKey)").metadata.first
    }

    // MARK: Raw

    /// Any server path, as raw bytes (lyrics come as text, not as a MediaContainer).
    public func rawData(_ path: String, query: [URLQueryItem] = [], accept: String? = nil) async throws -> Data {
        var headers = client.headers(token: token)
        if let accept { headers["Accept"] = accept }
        let request = HTTPClient.request(try url(path, query: query), headers: headers)
        return try await http.data(for: request)
    }

    // MARK: Ratings

    /// Sets an item's star rating, 0…5 (Plex stores 0…10); `nil` clears it.
    public func rate(_ ratingKey: String, stars: Double?) async throws {
        let rating = stars.map { String(Int(($0 * 2).rounded())) } ?? "-1"
        let request = HTTPClient.request(try url("/:/rate", query: [
            URLQueryItem(name: "key", value: ratingKey),
            URLQueryItem(name: "identifier", value: "com.plexapp.plugins.library"),
            URLQueryItem(name: "rating", value: rating),
        ]), method: "PUT", headers: client.headers(token: token))
        _ = try await http.data(for: request)
    }

    // MARK: Playlists

    public func playlists() async throws -> [PlexMetadata] {
        try await container("/playlists", query: [
            URLQueryItem(name: "playlistType", value: "audio"),
        ]).metadata
    }

    public func playlistItems(_ ratingKey: String) async throws -> [PlexMetadata] {
        try await container("/playlists/\(ratingKey)/items").metadata
    }

    // MARK: Search

    /// Results grouped by type (artists, albums, tracks…), as Plex ranks them.
    public func search(_ query: String, in section: PlexLibrarySection?, limit: Int = 10) async throws -> [PlexHub] {
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let section { items.append(URLQueryItem(name: "sectionId", value: section.key)) }
        return try await container("/hubs/search", query: items).hubs.filter { !$0.metadata.isEmpty }
    }

    // MARK: URLs

    /// A resized image from Plex's photo transcoder.
    public func imageURL(for path: String?, size: Int) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return try? url("/photo/:/transcode", query: [
            URLQueryItem(name: "url", value: path),
            URLQueryItem(name: "width", value: String(size)),
            URLQueryItem(name: "height", value: String(size)),
            URLQueryItem(name: "minSize", value: "1"),
            URLQueryItem(name: "upscale", value: "1"),
            URLQueryItem(name: "X-Plex-Token", value: token),
        ])
    }

    /// The original file, untouched (direct play). FLAC up to 24-bit/192 kHz plays natively.
    public func directStreamURL(for track: PlexMetadata) -> URL? {
        guard let key = track.primaryPart?.key else { return nil }
        return try? url(key, query: [URLQueryItem(name: "X-Plex-Token", value: token)])
    }

    /// Audio converted by the server's universal transcoder to `bitrate` kbps.
    public func transcodedStreamURL(
        for track: PlexMetadata,
        bitrate: Int,
        protocol transcodeProtocol: TranscodeProtocol,
        sessionID: String = UUID().uuidString
    ) -> URL? {
        let fileExtension = transcodeProtocol == .hls ? "m3u8" : "mp3"
        // Plex has no built-in music profile for unknown clients: declare what we accept.
        let target = transcodeProtocol == .hls
            ? "add-transcode-target(type=musicProfile&context=streaming&protocol=hls&container=mpegts&audioCodec=aac)"
            : "add-transcode-target(type=musicProfile&context=streaming&protocol=http&container=mp3&audioCodec=mp3)"
        return try? url("/music/:/transcode/universal/start.\(fileExtension)", query: [
            URLQueryItem(name: "path", value: "/library/metadata/\(track.ratingKey)"),
            URLQueryItem(name: "mediaIndex", value: "0"),
            URLQueryItem(name: "partIndex", value: "0"),
            URLQueryItem(name: "protocol", value: transcodeProtocol.rawValue),
            URLQueryItem(name: "directPlay", value: "0"),
            URLQueryItem(name: "directStream", value: "0"),
            URLQueryItem(name: "musicBitrate", value: String(bitrate)),
            URLQueryItem(name: "maxAudioBitrate", value: String(bitrate)),
            URLQueryItem(name: "session", value: sessionID),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: sessionID),
            URLQueryItem(name: "X-Plex-Client-Identifier", value: client.identifier),
            URLQueryItem(name: "X-Plex-Product", value: client.product),
            URLQueryItem(name: "X-Plex-Platform", value: client.platform),
            URLQueryItem(name: "X-Plex-Device", value: client.device),
            URLQueryItem(name: "X-Plex-Client-Profile-Extra", value: target),
            URLQueryItem(name: "X-Plex-Token", value: token),
        ])
    }

    /// Plex only starts serving a transcode once a `decision` request was made for its
    /// session: call this before handing a transcoded URL to a downloader.
    /// The original audio over HLS, kept lossless: Plex packs FLAC into fMP4 segments
    /// at the source's bit depth and sample rate (24/96 stays 24/96).
    ///
    /// Why not the file itself: AVFoundation can't seek a streamed FLAC exactly. It
    /// guesses a byte offset from the average bitrate, lands tens of seconds off and still
    /// reports the requested time. HLS segments are indexed, so seeking is exact.
    public func losslessStreamURL(for track: PlexMetadata, sessionID: String = UUID().uuidString) -> URL? {
        let target = "add-transcode-target(type=musicProfile&context=streaming&protocol=hls&container=mp4&audioCodec=flac)"
        return try? url("/music/:/transcode/universal/start.m3u8", query: [
            URLQueryItem(name: "path", value: "/library/metadata/\(track.ratingKey)"),
            URLQueryItem(name: "mediaIndex", value: "0"),
            URLQueryItem(name: "partIndex", value: "0"),
            URLQueryItem(name: "protocol", value: TranscodeProtocol.hls.rawValue),
            URLQueryItem(name: "directPlay", value: "0"),
            URLQueryItem(name: "directStream", value: "1"),
            URLQueryItem(name: "directStreamAudio", value: "1"),
            URLQueryItem(name: "session", value: sessionID),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: sessionID),
            URLQueryItem(name: "X-Plex-Client-Identifier", value: client.identifier),
            URLQueryItem(name: "X-Plex-Product", value: client.product),
            URLQueryItem(name: "X-Plex-Platform", value: client.platform),
            URLQueryItem(name: "X-Plex-Device", value: client.device),
            URLQueryItem(name: "X-Plex-Client-Profile-Extra", value: target),
            URLQueryItem(name: "X-Plex-Token", value: token),
        ])
    }

    public func prepareTranscode(_ startURL: URL) async {
        guard var components = URLComponents(url: startURL, resolvingAgainstBaseURL: false) else { return }
        components.path = components.path.replacingOccurrences(
            of: #"/start\.\w+$"#, with: "/decision", options: .regularExpression)
        guard let url = components.url, url != startURL else { return }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        _ = try? await http.session.data(for: request)
    }

    /// The URL to play or download `track` at `quality`.
    public func streamURL(for track: PlexMetadata, quality: PlaybackQuality, protocol transcodeProtocol: TranscodeProtocol = .hls) -> URL? {
        guard let bitrate = quality.bitrate else {
            // Streaming the original: lossless HLS (exact seeking). A download keeps the file.
            return transcodeProtocol == .hls ? losslessStreamURL(for: track) : directStreamURL(for: track)
        }
        return transcodedStreamURL(for: track, bitrate: bitrate, protocol: transcodeProtocol)
    }

    // MARK: Playback reporting

    public enum PlaybackState: String, Sendable {
        case playing, paused, stopped
    }

    /// Tells the server what is playing, so "recently played", play counts and the
    /// Plex dashboard stay up to date. Call every ~10 s and on every state change.
    public func reportTimeline(
        track: PlexMetadata,
        state: PlaybackState,
        position: TimeInterval
    ) async throws {
        var query = [
            URLQueryItem(name: "ratingKey", value: track.ratingKey),
            URLQueryItem(name: "key", value: "/library/metadata/\(track.ratingKey)"),
            URLQueryItem(name: "state", value: state.rawValue),
            URLQueryItem(name: "time", value: String(Int(position * 1000))),
        ]
        if let duration = track.duration {
            query.append(URLQueryItem(name: "duration", value: String(duration)))
        }
        let request = HTTPClient.request(try url("/:/timeline", query: query), headers: client.headers(token: token))
        _ = try await http.data(for: request)
    }
}
