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

    public func artists(in section: PlexLibrarySection) async throws -> [PlexMetadata] {
        try await container("/library/sections/\(section.key)/all", query: [
            URLQueryItem(name: "type", value: String(PlexMetadataKind.artist.rawValue)),
            URLQueryItem(name: "sort", value: "titleSort"),
        ]).metadata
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

    /// Albums of an artist, or tracks of an album.
    public func children(of ratingKey: String) async throws -> [PlexMetadata] {
        try await container("/library/metadata/\(ratingKey)/children").metadata
    }

    /// Every track under an artist or album.
    public func allTracks(of ratingKey: String) async throws -> [PlexMetadata] {
        try await container("/library/metadata/\(ratingKey)/allLeaves").metadata
    }

    public func metadata(_ ratingKey: String) async throws -> PlexMetadata? {
        try await container("/library/metadata/\(ratingKey)").metadata.first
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
