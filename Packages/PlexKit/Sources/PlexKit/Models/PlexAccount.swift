import Foundation

/// A PIN used for the plex.tv "link" sign-in flow.
public struct PlexPin: Decodable, Sendable, Hashable {
    public let id: Int
    public let code: String
    public let authToken: String?
    public let expiresIn: Int?
}

public struct PlexUser: Decodable, Sendable, Hashable {
    public let id: Int
    public let uuid: String
    public let username: String?
    public let title: String?
    public let thumb: String?

    public var displayName: String { title ?? username ?? "Plex" }
}

/// A device on the account (a server, a player…), from plex.tv `/api/v2/resources`.
public struct PlexResource: Decodable, Sendable, Hashable, Identifiable {
    public let name: String
    public let product: String?
    public let productVersion: String?
    public let platform: String?
    public let clientIdentifier: String
    public let provides: String
    public let owned: Bool?
    public let accessToken: String?
    public let presence: Bool?
    public let connections: [PlexConnection]

    public var id: String { clientIdentifier }
    public var isServer: Bool { provides.split(separator: ",").contains("server") }

    enum CodingKeys: String, CodingKey {
        case name, product, productVersion, platform, clientIdentifier, provides
        case owned, accessToken, presence, connections
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        product = try c.decodeIfPresent(String.self, forKey: .product)
        productVersion = try c.decodeIfPresent(String.self, forKey: .productVersion)
        platform = try c.decodeIfPresent(String.self, forKey: .platform)
        clientIdentifier = try c.decode(String.self, forKey: .clientIdentifier)
        provides = try c.decodeIfPresent(String.self, forKey: .provides) ?? ""
        owned = try c.decodeIfPresent(Bool.self, forKey: .owned)
        accessToken = try c.decodeIfPresent(String.self, forKey: .accessToken)
        presence = try c.decodeIfPresent(Bool.self, forKey: .presence)
        connections = try c.decodeIfPresent([PlexConnection].self, forKey: .connections) ?? []
    }
}

public struct PlexConnection: Decodable, Sendable, Hashable {
    public let scheme: String
    public let address: String
    public let port: Int
    public let uri: String
    public let local: Bool
    public let relay: Bool
    public let ipv6: Bool

    public var url: URL? { URL(string: uri) }

    enum CodingKeys: String, CodingKey {
        case scheme = "protocol"
        case address, port, uri, local, relay
        case ipv6 = "IPv6"
    }

    public init(scheme: String, address: String, port: Int, uri: String, local: Bool, relay: Bool, ipv6: Bool = false) {
        self.scheme = scheme
        self.address = address
        self.port = port
        self.uri = uri
        self.local = local
        self.relay = relay
        self.ipv6 = ipv6
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scheme = try c.decodeIfPresent(String.self, forKey: .scheme) ?? "https"
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 32400
        uri = try c.decode(String.self, forKey: .uri)
        local = try c.decodeIfPresent(Bool.self, forKey: .local) ?? false
        relay = try c.decodeIfPresent(Bool.self, forKey: .relay) ?? false
        ipv6 = try c.decodeIfPresent(Bool.self, forKey: .ipv6) ?? false
    }
}
