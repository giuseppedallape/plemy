import SwiftUI
import PlexKit

struct PlaylistsView: View {
    @Environment(Library.self) private var library

    var body: some View {
        AsyncContent {
            try await library.server.playlists()
        } content: { playlists in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
                    ForEach(playlists) { playlist in
                        NavigationLink(value: playlist) {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(path: playlist.artworkPath, size: 180)
                                    .zoomSource(playlist.ratingKey)
                                Text(playlist.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                if let count = playlist.leafCount {
                                    Text("\(count) songs")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.pressableCard)
                        .playbackContextMenu(for: playlist)
                    }
                }
                .padding()
            }
            .overlay {
                if playlists.isEmpty {
                    ContentUnavailableView("No Playlists", systemImage: "music.note.list")
                }
            }
        }
        .navigationTitle("Playlists")
    }
}

struct PlaylistDetailView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    let playlist: PlexMetadata

    var body: some View {
        AsyncContent {
            try await library.server.playlistItems(playlist.ratingKey)
        } content: { tracks in
            List {
                VStack(spacing: 14) {
                    ArtworkView(path: playlist.artworkPath, size: 600, cornerRadius: 10)
                        .frame(maxWidth: 280)
                        .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
                    Text(playlist.title)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    PlayShuffleButtons {
                        player.play(tracks)
                    } shuffle: {
                        player.play(tracks, shuffled: true)
                    }
                    .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)

                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    Button { player.play(tracks, startingAt: index) } label: {
                        TrackRow(track: track, showsArtwork: true)
                    }
                    .buttonStyle(.plain)
                    .playbackContextMenu(for: track)
                }
            }
            .listStyle(.plain)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    DownloadToolbarButton(tracks: tracks)
                }
            }
        }
        .playbackToolbarMenu(for: playlist)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
