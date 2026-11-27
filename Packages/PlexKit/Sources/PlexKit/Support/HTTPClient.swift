import Foundation

public enum PlexError: Error, Sendable, Equatable {
    case invalidURL
    case unauthorized
    case http(status: Int)
    case decoding(String)
    case noReachableConnection
    case pinExpired
    /// HTTP 429. `retryAfter` comes from the `Retry-After` header when present.
    case rateLimited(retryAfter: TimeInterval?)
}

struct HTTPClient: Sendable {
    var session: URLSession = .shared

    static let decoder = JSONDecoder()

    func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return data }
        switch http.statusCode {
        case 200..<300: return data
        case 401: throw PlexError.unauthorized
        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw PlexError.rateLimited(retryAfter: retryAfter)
        default: throw PlexError.http(status: http.statusCode)
        }
    }

    func decode<T: Decodable>(_ type: T.Type, from request: URLRequest) async throws -> T {
        let data = try await data(for: request)
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw PlexError.decoding(String(describing: error))
        }
    }

    static func request(
        _ url: URL,
        method: String = "GET",
        headers: [String: String],
        timeout: TimeInterval = 30
    ) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }
}
