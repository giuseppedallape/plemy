import Foundation

/// Picks the best working address for a server: local first, then remote, relay last.
public enum PlexConnectionResolver {

    /// Connections sorted from most to least preferred.
    public static func ranked(_ connections: [PlexConnection]) -> [PlexConnection] {
        connections.enumerated()
            .sorted { lhs, rhs in
                let l = score(lhs.element), r = score(rhs.element)
                return l == r ? lhs.offset < rhs.offset : l < r
            }
            .map(\.element)
    }

    private static func score(_ c: PlexConnection) -> Int {
        var score = 0
        if c.relay { score += 100 }
        if !c.local { score += 10 }
        if c.scheme != "https" { score += 1 }
        if c.ipv6 { score += 2 }
        return score
    }

    /// Probes all connections in parallel and returns the most preferred one that answers.
    ///
    /// Returns as soon as no better-ranked connection is still pending, so a reachable
    /// local server is picked without waiting for remote probes to time out.
    public static func resolve(
        _ resource: PlexResource,
        client: PlexClientInfo,
        session: URLSession = .shared,
        timeout: TimeInterval = 5
    ) async throws -> PlexConnection {
        let candidates = ranked(resource.connections)
        guard !candidates.isEmpty else { throw PlexError.noReachableConnection }
        let headers = client.headers(token: resource.accessToken)

        return try await withThrowingTaskGroup(of: (Int, Bool).self) { group in
            for (index, connection) in candidates.enumerated() {
                group.addTask {
                    (index, await probe(connection, headers: headers, session: session, timeout: timeout))
                }
            }
            var pending = Set(candidates.indices)
            var best: Int?
            for try await (index, reachable) in group {
                pending.remove(index)
                if reachable { best = min(best ?? index, index) }
                if let best, pending.allSatisfy({ $0 > best }) {
                    group.cancelAll()
                    return candidates[best]
                }
            }
            throw PlexError.noReachableConnection
        }
    }

    private static func probe(
        _ connection: PlexConnection,
        headers: [String: String],
        session: URLSession,
        timeout: TimeInterval
    ) async -> Bool {
        guard let url = connection.url?.appending(path: "identity") else { return false }
        let request = HTTPClient.request(url, headers: headers, timeout: timeout)
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }
}
