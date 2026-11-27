import Foundation

struct MediaContainerResponse: Decodable {
    let mediaContainer: MediaContainer

    enum CodingKeys: String, CodingKey {
        case mediaContainer = "MediaContainer"
    }
}

/// The envelope every Plex Media Server response is wrapped in.
public struct MediaContainer: Decodable, Sendable {
    public let size: Int
    public let totalSize: Int?
    public let directories: [PlexLibrarySection]
    public let metadata: [PlexMetadata]
    public let hubs: [PlexHub]

    enum CodingKeys: String, CodingKey {
        case size, totalSize
        case directories = "Directory"
        case metadata = "Metadata"
        case hubs = "Hub"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = try c.decodeIfPresent(Int.self, forKey: .size) ?? 0
        totalSize = try c.decodeIfPresent(Int.self, forKey: .totalSize)
        directories = try c.decodeIfPresent([PlexLibrarySection].self, forKey: .directories) ?? []
        metadata = try c.decodeIfPresent([PlexMetadata].self, forKey: .metadata) ?? []
        hubs = try c.decodeIfPresent([PlexHub].self, forKey: .hubs) ?? []
    }
}

public struct PlexLibrarySection: Decodable, Sendable, Hashable, Identifiable {
    public let key: String
    public let title: String
    public let type: String
    public let uuid: String?

    public var id: String { key }
    public var isMusic: Bool { type == "artist" }
}

public struct PlexHub: Decodable, Sendable, Hashable, Identifiable {
    public let hubIdentifier: String
    public let title: String
    public let type: String
    public let size: Int
    public let metadata: [PlexMetadata]

    public var id: String { hubIdentifier }

    enum CodingKeys: String, CodingKey {
        case hubIdentifier, title, type, size
        case metadata = "Metadata"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hubIdentifier = try c.decode(String.self, forKey: .hubIdentifier)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        size = try c.decodeIfPresent(Int.self, forKey: .size) ?? 0
        metadata = try c.decodeIfPresent([PlexMetadata].self, forKey: .metadata) ?? []
    }
}
