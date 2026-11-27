import Foundation

/// Talks to plex.tv: sign-in with a PIN, account info, and the list of servers.
public struct PlexTVClient: Sendable {
    public let client: PlexClientInfo
    private let http: HTTPClient

    private static let api = URL(string: "https://plex.tv/api/v2")!
    private static let clientsAPI = URL(string: "https://clients.plex.tv/api/v2")!

    public init(client: PlexClientInfo, session: URLSession = .shared) {
        self.client = client
        self.http = HTTPClient(session: session)
    }

    // MARK: Sign-in

    /// Creates a PIN, then poll with `waitForToken(pin:)`.
    /// - Parameter strong: `true` for the browser flow (`authURL(for:)`); `false` for a short
    ///   4-character code the user types at plex.tv/link (TVs, Apple Watch).
    public func createPin(strong: Bool = true) async throws -> PlexPin {
        var components = URLComponents(url: Self.api.appending(path: "pins"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "strong", value: strong ? "true" : "false")]
        let request = HTTPClient.request(components.url!, method: "POST", headers: client.headers())
        return try await http.decode(PlexPin.self, from: request)
    }

    public func checkPin(id: Int) async throws -> PlexPin {
        let request = HTTPClient.request(Self.api.appending(path: "pins/\(id)"), headers: client.headers())
        return try await http.decode(PlexPin.self, from: request)
    }

    /// The plex.tv page where the user approves this app.
    /// - Parameter forwardURL: where plex.tv sends the browser once approved (e.g. `plemy://auth`).
    public func authURL(for pin: PlexPin, forwardURL: URL? = nil) -> URL {
        func encode(_ value: String) -> String {
            // RFC 3986 unreserved characters only.
            let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
        }
        var fragment = "?clientID=\(encode(client.identifier))"
            + "&code=\(encode(pin.code))"
            + "&context%5Bdevice%5D%5Bproduct%5D=\(encode(client.product))"
        if let forwardURL {
            fragment += "&forwardUrl=\(encode(forwardURL.absoluteString))"
        }
        return URL(string: "https://app.plex.tv/auth#\(fragment)")!
    }

    /// Polls the PIN until the user approves it. Throws `CancellationError` when the task is cancelled.
    ///
    /// When plex.tv rate-limits (HTTP 429) it waits as long as asked and keeps going.
    public func waitForToken(pin: PlexPin, interval: Duration = .seconds(3)) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(pin.expiresIn ?? 1800)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            do {
                if let token = try await checkPin(id: pin.id).authToken, !token.isEmpty {
                    return token
                }
                try await Task.sleep(for: interval)
            } catch PlexError.rateLimited(let retryAfter) {
                let wait = min(max(retryAfter ?? 15, 5), 60)
                try await Task.sleep(for: .seconds(wait))
            }
        }
        throw PlexError.pinExpired
    }

    // MARK: Account

    public func user(token: String) async throws -> PlexUser {
        let request = HTTPClient.request(Self.api.appending(path: "user"), headers: client.headers(token: token))
        return try await http.decode(PlexUser.self, from: request)
    }

    /// The Plex Media Servers this account can reach.
    public func servers(token: String) async throws -> [PlexResource] {
        var components = URLComponents(url: Self.clientsAPI.appending(path: "resources"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "includeHttps", value: "1"),
            URLQueryItem(name: "includeRelay", value: "1"),
            URLQueryItem(name: "includeIPv6", value: "1"),
        ]
        let request = HTTPClient.request(components.url!, headers: client.headers(token: token))
        return try await http.decode([PlexResource].self, from: request).filter(\.isServer)
    }
}
