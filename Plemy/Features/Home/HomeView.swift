import SwiftUI
import PlexKit

struct HomeView: View {
    @Environment(Library.self) private var library

    @State private var recentlyPlayed: [PlexMetadata] = []
    @State private var recentlyAdded: [PlexMetadata] = []
    @State private var isLoading = true
    @State private var showsSettings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if !recentlyPlayed.isEmpty {
                    AlbumShelf(title: "Recently Played", albums: recentlyPlayed)
                }
                if !recentlyAdded.isEmpty {
                    AlbumShelf(title: "Recently Added", albums: recentlyAdded)
                }
            }
            .padding(.vertical)
        }
        .overlay {
            if isLoading && recentlyAdded.isEmpty { ProgressView() }
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem {
                Button("Settings", systemImage: "person.crop.circle") { showsSettings = true }
            }
        }
        .sheet(isPresented: $showsSettings) {
            NavigationStack { SettingsView() }
        }
        .plexDestinations()
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        defer { isLoading = false }
        async let played = library.server.recentlyPlayedAlbums(in: library.section, limit: 20)
        async let added = library.server.recentlyAddedAlbums(in: library.section, limit: 30)
        recentlyPlayed = (try? await played) ?? recentlyPlayed
        recentlyAdded = (try? await added) ?? recentlyAdded
    }
}
