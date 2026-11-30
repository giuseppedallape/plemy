import SwiftUI
import PlexKit

struct SearchView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    @State private var query = ""
    @State private var hubs: [PlexHub] = []
    @State private var isSearching = false

    private static let supportedTypes: Set<String> = ["artist", "album", "track", "playlist"]

    var body: some View {
        List {
            ForEach(hubs) { hub in
                Section(hub.title) {
                    ForEach(Array(hub.metadata.enumerated()), id: \.element.id) { index, item in
                        if item.kind == .track {
                            Button { player.play(hub.metadata, startingAt: index) } label: {
                                TrackRow(track: item, showsArtwork: true)
                            }
                            .buttonStyle(.plain)
                            .playbackContextMenu(for: item)
                        } else {
                            NavigationLink(value: item) {
                                SearchResultRow(item: item)
                            }
                            .playbackContextMenu(for: item)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if query.isEmpty {
                ContentUnavailableView(
                    "Search Your Library",
                    systemImage: "magnifyingglass",
                    description: Text("Find artists, albums, songs and playlists.")
                )
            } else if hubs.isEmpty && !isSearching {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, prompt: "Artists, Albums, Songs")
        .plexDestinations()
        .task(id: query) { await search() }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            hubs = []
            return
        }
        isSearching = true
        defer { isSearching = false }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled,
              let results = try? await library.server.search(text, in: library.section) else { return }
        hubs = results.filter { Self.supportedTypes.contains($0.type) }
    }
}

private struct SearchResultRow: View {
    let item: PlexMetadata

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(path: item.artworkPath, size: 48, cornerRadius: 4, isCircle: item.kind == .artist)
                .zoomSource(item.ratingKey)
                .frame(width: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var subtitle: LocalizedStringKey {
        switch item.kind {
        case .artist: "Artist"
        case .album: item.artistName.map { "Album · \($0)" } ?? "Album"
        case .playlist: "Playlist"
        default: ""
        }
    }
}
