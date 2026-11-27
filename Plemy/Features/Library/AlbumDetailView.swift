import SwiftUI
import PlexKit

struct AlbumDetailView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    let album: PlexMetadata

    var body: some View {
        AsyncContent {
            try await library.server.children(of: album.ratingKey)
        } content: { tracks in
            List {
                header(tracks: tracks)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))

                let discs = Dictionary(grouping: tracks) { $0.parentIndex ?? 1 }
                ForEach(discs.keys.sorted(), id: \.self) { disc in
                    Section {
                        ForEach(discs[disc] ?? []) { track in
                            Button {
                                player.play(tracks, startingAt: tracks.firstIndex(of: track) ?? 0)
                            } label: {
                                TrackRow(track: track)
                            }
                            .buttonStyle(.plain)
                            .playbackContextMenu(for: track)
                        }
                    } header: {
                        if discs.count > 1 {
                            Text("Disc \(disc)")
                        }
                    }
                }

                footer(tracks: tracks)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
        }
        .playbackToolbarMenu(for: album)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func header(tracks: [PlexMetadata]) -> some View {
        VStack(spacing: 14) {
            ArtworkView(path: album.artworkPath, size: 600, cornerRadius: 10)
                .frame(maxWidth: 280)
                .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
                .padding(.top, 8)

            VStack(spacing: 4) {
                Text(album.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                if let artist = album.artistName {
                    Text(artist)
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
                if let year = album.year {
                    Text(String(year))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            PlayShuffleButtons {
                player.play(tracks)
            } shuffle: {
                player.play(tracks, shuffled: true)
            }
            .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
    }

    private func footer(tracks: [PlexMetadata]) -> some View {
        let minutes = Int(tracks.compactMap(\.durationSeconds).reduce(0, +) / 60)
        return Text("\(tracks.count) songs, \(minutes) minutes")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 8)
    }
}
