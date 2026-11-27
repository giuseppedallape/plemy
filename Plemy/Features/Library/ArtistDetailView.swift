import SwiftUI
import PlexKit

struct ArtistDetailView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    let artist: PlexMetadata

    var body: some View {
        AsyncContent {
            try await library.server.children(of: artist.ratingKey)
                .sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        } content: { albums in
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 14) {
                        ArtworkView(path: artist.thumb, size: 220, isCircle: true)
                            .frame(maxWidth: 200)
                        Text(artist.title)
                            .font(.largeTitle.bold())
                            .multilineTextAlignment(.center)
                        PlayShuffleButtons {
                            playAll(shuffled: false)
                        } shuffle: {
                            playAll(shuffled: true)
                        }
                        .frame(maxWidth: 420)
                    }
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Albums")
                            .font(.title2.bold())
                            .padding(.horizontal)
                        AlbumGrid(albums: albums, showsArtist: false)
                    }
                }
                .padding(.vertical)
            }
        }
        .navigationTitle(artist.title)
        .playbackToolbarMenu(for: artist)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func playAll(shuffled: Bool) {
        Task {
            guard let tracks = try? await library.server.allTracks(of: artist.ratingKey) else { return }
            player.play(tracks, shuffled: shuffled)
        }
    }
}
