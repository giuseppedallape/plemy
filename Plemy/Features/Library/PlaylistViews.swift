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

/// A playlist, like an album page: the cover's colour, header at once, tracks below
/// with their artwork and a "…" menu each.
struct PlaylistDetailView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    let playlist: PlexMetadata

    @State private var tracks: [PlexMetadata]?
    @State private var loadError: String?
    @State private var palette: ArtworkPalette?

    init(playlist: PlexMetadata) {
        self.playlist = playlist
        _palette = State(initialValue: PaletteCache.shared.immediate(playlist.artworkPath))
    }

    var body: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 18, trailing: 20))
                .listRowBackground(Color.clear)

            if let tracks {
                ForEach(tracks) { track in
                    TrackListRow(track: track, tracks: tracks, showsArtwork: true)
                }
                footer(tracks)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                Group {
                    if let loadError {
                        VStack(spacing: 10) {
                            Text(loadError)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Button("Retry") { Task { await load() } }
                                .buttonStyle(.bordered)
                        }
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .animation(.easeOut(duration: 0.25), value: tracks == nil)
        .playbackToolbarMenu(for: playlist)
        .artworkTinted(palette)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            if tracks == nil { await load() }
        }
        .task {
            guard palette == nil else { return }
            palette = await PaletteCache.shared.palette(for: playlist.artworkPath, library: library)
        }
    }

    private func load() async {
        loadError = nil
        do {
            tracks = try await library.server.playlistItems(playlist.ratingKey)
        } catch {
            loadError = error.localizedDescription
        }
    }

    private var header: some View {
        VStack(spacing: 16) {
            ArtworkView(path: playlist.artworkPath, size: 600, cornerRadius: 12)
                .frame(maxWidth: 270)
                .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
                .padding(.top, 4)

            VStack(spacing: 3) {
                Text(playlist.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                if let summary = playlist.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
            }

            HStack(spacing: 18) {
                RoundGlassButton(title: "Shuffle", systemImage: "shuffle") {
                    if let tracks { player.play(tracks, shuffled: true) }
                }
                PlayCapsuleButton(palette: palette) {
                    if let tracks { player.play(tracks) }
                }
                if let tracks {
                    DownloadToolbarButton(tracks: tracks, diameter: 50)
                } else {
                    RoundGlassButton(title: "Download", systemImage: "arrow.down") {}
                        .disabled(true)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }

    private func footer(_ tracks: [PlexMetadata]) -> some View {
        let minutes = Int(tracks.compactMap(\.durationSeconds).reduce(0, +) / 60)
        return Text("\(tracks.count) songs, \(minutes) minutes")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 8)
            .padding(.bottom, 24)
    }
}
