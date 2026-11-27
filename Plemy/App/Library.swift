import SwiftUI
import PlexKit

/// The connected server and its music library. Injected into the environment once ready.
@Observable
final class Library {
    let server: PlexServerClient
    let section: PlexLibrarySection
    let connection: PlexConnection

    @ObservationIgnored var qualityCache: [String: AudioQuality] = [:]

    init(server: PlexServerClient, section: PlexLibrarySection, connection: PlexConnection) {
        self.server = server
        self.section = section
        self.connection = connection
    }

    var connectionKind: LocalizedStringKey {
        if connection.relay { "Relay" } else if connection.local { "Local" } else { "Remote" }
    }

    /// Artwork URL sized for `points` on screen. Sizes are bucketed so the URL cache is shared.
    func imageURL(_ path: String?, points: CGFloat) -> URL? {
        let pixels = points * 3
        let bucket = [120, 300, 600, 1200].first { CGFloat($0) >= pixels } ?? 1200
        return server.imageURL(for: path, size: bucket)
    }
}
