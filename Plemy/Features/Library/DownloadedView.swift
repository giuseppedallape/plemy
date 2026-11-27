import SwiftUI
import PlexKit

/// Music available offline, grouped by album. Works without a server connection.
struct DownloadedView: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(PlayerModel.self) private var player

    var body: some View {
        let albums = downloads.albums
        List {
            ForEach(albums) { album in
                Section {
                    ForEach(album.tracks) { track in
                        Button {
                            player.play(album.tracks, startingAt: album.tracks.firstIndex(of: track) ?? 0)
                        } label: {
                            TrackRow(track: track)
                        }
                        .buttonStyle(.plain)
                        .playbackContextMenu(for: track)
                    }
                    .onDelete { offsets in
                        downloads.remove(offsets.map { album.tracks[$0] })
                    }
                } header: {
                    header(for: album)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if albums.isEmpty {
                ContentUnavailableView(
                    "No Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Download albums and playlists to listen without a connection.")
                )
            }
        }
        .navigationTitle("Downloaded")
        .toolbar {
            if !albums.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Shuffle", systemImage: "shuffle") {
                        player.play(albums.flatMap(\.tracks), shuffled: true)
                    }
                }
            }
        }
    }

    private func header(for album: DownloadManager.Album) -> some View {
        HStack(spacing: 12) {
            ArtworkView(path: album.artworkPath, size: 56, cornerRadius: 6)
                .frame(width: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title)
                    .font(.headline)
                    // Section headers dim their content; the title should read as primary.
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                if let artist = album.artist {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                player.play(album.tracks)
            } label: {
                Image(systemName: "play.fill")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(.tint.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityLabel(Text("Play"))
        }
        .textCase(nil)
        .padding(.vertical, 6)
    }
}
