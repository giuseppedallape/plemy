import SwiftUI
import PlexKit

// MARK: - Featured

/// Big cards at the top of Home, one per screen width: the cover, then a band in its
/// colour with what the card is about.
struct FeaturedCarousel: View {
    struct Item: Identifiable {
        let caption: LocalizedStringKey
        let album: PlexMetadata
        var id: String { album.ratingKey }
    }

    let items: [Item]

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                ForEach(items) { item in
                    PlexLink(item: item.album, context: "featured") {
                        FeaturedCard(item: item)
                    }
                    .buttonStyle(.pressableCard)
                    .playbackContextMenu(for: item.album)
                    .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.72, 320) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
    }
}

private struct FeaturedCard: View {
    @Environment(Library.self) private var library
    let item: FeaturedCarousel.Item

    @State private var palette: ArtworkPalette?

    init(item: FeaturedCarousel.Item) {
        self.item = item
        _palette = State(initialValue: PaletteCache.shared.immediate(item.album.artworkPath))
    }

    var body: some View {
        let shown = palette ?? .neutral
        VStack(alignment: .leading, spacing: 0) {
            ArtworkView(path: item.album.artworkPath, size: 420, cornerRadius: 0, showsBorder: false)
                .zoomSourceHere()
            VStack(alignment: .leading, spacing: 2) {
                Text(item.caption)
                    .font(.caption.weight(.bold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Text(item.album.title)
                    .font(.title3.bold())
                    .lineLimit(1)
                if let artist = item.album.artistName {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(shown.backgroundColor)
        }
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
        .environment(\.colorScheme, shown.isLight ? .light : .dark)
        .animation(.easeInOut(duration: 0.4), value: palette)
        .task {
            guard palette == nil else { return }
            palette = await PaletteCache.shared.palette(for: item.album.artworkPath, library: library)
        }
    }
}

// MARK: - Favourite songs

/// Five-star songs in a paged grid of four rows, like Apple Music's song shelves.
/// Tapping one plays the favourites from there.
struct FavoriteSongsShelf: View {
    @Environment(PlayerModel.self) private var player
    let tracks: [PlexMetadata]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Favorites")
                    .font(.title2.bold())
                Spacer()
                Button {
                    player.play(tracks, shuffled: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .labelStyle(.iconOnly)
                        .font(.headline)
                }
                .tint(.accentColor)
            }
            .padding(.horizontal)

            ScrollView(.horizontal) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(56), spacing: 4), count: min(tracks.count, 4)), spacing: 16) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            player.play(tracks, startingAt: index)
                        } label: {
                            TrackRow(track: track, showsArtwork: true, showsDuration: false)
                        }
                        .buttonStyle(.plain)
                        .playbackContextMenu(for: track)
                        .containerRelativeFrame(.horizontal) { width, _ in min(width - 56, 360) }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }
}

// MARK: - Artists

/// Round artist photos with their names, like Apple Music's artist shelves.
struct ArtistShelf: View {
    let title: LocalizedStringKey
    let artists: [PlexMetadata]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title2.bold())
                .padding(.horizontal)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(artists) { artist in
                        PlexLink(item: artist, context: "topArtists") {
                            VStack(spacing: 8) {
                                ArtworkView(path: artist.thumb, size: 120, isCircle: true)
                                    .frame(width: 120)
                                    .zoomSourceHere()
                                Text(artist.title)
                                    .font(.subheadline)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .frame(width: 120)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.pressableCard)
                        .playbackContextMenu(for: artist)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }
}
