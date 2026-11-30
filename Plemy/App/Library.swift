import SwiftUI
import PlexKit

/// The connected server and its music library. Injected into the environment once ready.
@Observable
final class Library {
    let server: PlexServerClient
    let section: PlexLibrarySection
    let connection: PlexConnection

    @ObservationIgnored var qualityCache: [String: AudioQuality] = [:]
    @ObservationIgnored var lyricsCache: [String: Lyrics] = [:]
    @ObservationIgnored var noLyrics: Set<String> = []
    /// Translations already made (lyrics by track key, biographies by artist key).
    @ObservationIgnored var translations: [String: [Int: String]] = [:]
    /// Favourites changed in this session (the items we hold keep the old rating).
    private var favoriteOverrides: [String: Bool] = [:]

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

    // MARK: Favourites

    /// A favourite is a 5-star rating in Plex, like Plexamp's loved tracks.
    func isFavorite(_ item: PlexMetadata) -> Bool {
        favoriteOverrides[item.ratingKey] ?? ((item.userRating ?? 0) >= 10)
    }

    /// Flips at once; undone if the server refuses.
    func toggleFavorite(_ item: PlexMetadata) {
        let favorite = !isFavorite(item)
        favoriteOverrides[item.ratingKey] = favorite
        Task {
            do {
                try await server.rate(item.ratingKey, stars: favorite ? 5 : nil)
            } catch {
                favoriteOverrides[item.ratingKey] = !favorite
            }
        }
    }
}
