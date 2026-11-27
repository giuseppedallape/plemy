import SwiftUI
import PlexKit

struct WatchAlbumsView: View {
    @Environment(WatchModel.self) private var model
    @State private var albums: [PlexMetadata]?

    var body: some View {
        List {
            if let albums {
                ForEach(albums) { album in
                    NavigationLink {
                        WatchTrackListView(title: album.title, subtitle: album.artistName, artworkPath: album.artworkPath) {
                            try await model.server?.children(of: album.ratingKey) ?? []
                        }
                    } label: {
                        WatchItemRow(item: album)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Albums")
        .task {
            guard albums == nil, let server = model.server, let section = model.section else { return }
            albums = (try? await server.albums(in: section)) ?? []
        }
    }
}

struct WatchPlaylistsView: View {
    @Environment(WatchModel.self) private var model
    @State private var playlists: [PlexMetadata]?

    var body: some View {
        List {
            if let playlists {
                ForEach(playlists) { playlist in
                    NavigationLink {
                        WatchTrackListView(title: playlist.title, subtitle: nil, artworkPath: playlist.artworkPath) {
                            try await model.server?.playlistItems(playlist.ratingKey) ?? []
                        }
                    } label: {
                        WatchItemRow(item: playlist)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Playlists")
        .task {
            guard playlists == nil, let server = model.server else { return }
            playlists = (try? await server.playlists()) ?? []
        }
    }
}

struct WatchItemRow: View {
    let item: PlexMetadata

    var body: some View {
        HStack(spacing: 10) {
            WatchArtwork(path: item.artworkPath, size: 36)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .lineLimit(2)
                if let artist = item.artistName {
                    Text(artist)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

/// An album, playlist or downloaded album: play, shuffle, download, and the tracks.
struct WatchTrackListView: View {
    @Environment(WatchPlayer.self) private var player
    @Environment(PlexDownloadManager.self) private var downloads
    @Environment(WatchModel.self) private var model

    let title: String
    let subtitle: String?
    let artworkPath: String?
    let load: () async throws -> [PlexMetadata]

    @State private var tracks: [PlexMetadata]?

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    WatchArtwork(path: artworkPath, size: 80)
                    Text(title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.tint)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)

                if let tracks, !tracks.isEmpty {
                    HStack {
                        Button {
                            player.play(tracks)
                        } label: {
                            Image(systemName: "play.fill")
                        }
                        .accessibilityLabel(Text("Play"))
                        Button {
                            player.play(tracks, shuffled: true)
                        } label: {
                            Image(systemName: "shuffle")
                        }
                        .accessibilityLabel(Text("Shuffle"))
                        downloadButton(tracks)
                    }
                    .buttonStyle(.bordered)
                    .listRowBackground(Color.clear)
                }
            }

            if let tracks {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        player.play(tracks, startingAt: index)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(track.title)
                                    .lineLimit(2)
                                    .foregroundStyle(player.current?.id == track.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                if let artist = track.originalTitle {
                                    Text(artist)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            indicator(for: track)
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .task {
            guard tracks == nil else { return }
            tracks = (try? await load()) ?? []
        }
    }

    @ViewBuilder
    private func downloadButton(_ tracks: [PlexMetadata]) -> some View {
        switch downloads.state(of: tracks) {
        case nil:
            Button {
                downloads.download(tracks)
            } label: {
                Image(systemName: "arrow.down")
            }
            .disabled(model.phase != .ready)
            .accessibilityLabel(Text("Download"))
        case .downloading(let progress):
            Gauge(value: progress) {
                EmptyView()
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(.accentColor)
            .scaleEffect(0.5)
            .frame(maxWidth: .infinity)
        case .downloaded:
            Button(role: .destructive) {
                downloads.remove(tracks)
            } label: {
                Image(systemName: "checkmark.circle.fill")
            }
            .accessibilityLabel(Text("Remove Download"))
        }
    }

    @ViewBuilder
    private func indicator(for track: PlexMetadata) -> some View {
        switch downloads.state(of: track) {
        case .downloaded:
            Image(systemName: "arrow.down.circle.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .downloading:
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14)
        case nil:
            EmptyView()
        }
    }
}
