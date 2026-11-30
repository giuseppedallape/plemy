import SwiftUI
import PlexKit

/// Home, Apple Music style: big featured cards in their covers' colours, then shelves
/// of albums, your favourite songs, your most played artists and albums to rediscover.
struct HomeView: View {
    @Environment(Library.self) private var library

    @State private var recentlyPlayed: [PlexMetadata] = []
    @State private var recentlyAdded: [PlexMetadata] = []
    @State private var rediscover: [PlexMetadata] = []
    @State private var favorites: [PlexMetadata] = []
    @State private var topArtists: [PlexMetadata] = []
    @State private var isLoading = true
    @State private var showsSettings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                if !featured.isEmpty {
                    FeaturedCarousel(items: featured)
                }
                if !recentlyPlayed.isEmpty {
                    AlbumShelf(title: "Recently Played", context: "recentlyPlayed", albums: recentlyPlayed)
                }
                if !favorites.isEmpty {
                    FavoriteSongsShelf(tracks: favorites)
                }
                if !recentlyAdded.isEmpty {
                    AlbumShelf(title: "Recently Added", context: "recentlyAdded", albums: recentlyAdded)
                }
                if !topArtists.isEmpty {
                    ArtistShelf(title: "Your Top Artists", artists: topArtists)
                }
                if !rediscover.isEmpty {
                    AlbumShelf(title: "Rediscover", context: "rediscover", albums: rediscover)
                }
            }
            .padding(.vertical)
            .animation(.easeOut(duration: 0.3), value: isLoading)
        }
        .overlay {
            if isLoading && recentlyAdded.isEmpty { ProgressView() }
        }
        .tabTitle("Home")
        .toolbar {
            ToolbarItem {
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            }
        }
        .sheet(isPresented: $showsSettings) {
            NavigationStack { SettingsView() }
        }
        .task { await load() }
        // Stars change elsewhere (the player): refresh them whenever Home comes back.
        .onAppear { Task { await loadFavorites() } }
        .refreshable { await load() }
    }

    /// One card per kind: what you were listening to, what's new, what to rediscover.
    private var featured: [FeaturedCarousel.Item] {
        var items: [FeaturedCarousel.Item] = []
        if let album = recentlyPlayed.first {
            items.append(.init(caption: "Continue Listening", album: album))
        }
        if let album = recentlyAdded.first {
            items.append(.init(caption: "New in Your Library", album: album))
        }
        if let album = rediscover.first {
            items.append(.init(caption: "Rediscover", album: album))
        }
        return items
    }

    private func load() async {
        defer { isLoading = false }
        let server = library.server
        let section = library.section
        async let played = server.recentlyPlayedAlbums(in: section, limit: 20)
        async let added = server.recentlyAddedAlbums(in: section, limit: 30)
        async let old = server.rediscoverAlbums(in: section, limit: 20)
        async let artists = server.topArtists(in: section)
        async let favorites: Void = loadFavorites()
        recentlyPlayed = (try? await played) ?? recentlyPlayed
        recentlyAdded = (try? await added) ?? recentlyAdded
        topArtists = (try? await artists) ?? topArtists
        // Nothing played long ago yet (a young library): a random pick instead.
        if let old = try? await old, !old.isEmpty {
            rediscover = old
        } else if let random = try? await server.albums(in: section, sort: "random", limit: 20) {
            rediscover = random
        }
        await favorites
    }

    private func loadFavorites() async {
        if let tracks = try? await library.server.favoriteTracks(in: library.section) {
            withAnimation { favorites = tracks }
        }
    }
}
