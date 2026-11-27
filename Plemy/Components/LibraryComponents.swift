import SwiftUI
import PlexKit

// MARK: Navigation

extension View {
    /// Routes any `PlexMetadata` navigation value to its detail screen.
    func plexDestinations() -> some View {
        navigationDestination(for: PlexMetadata.self) { item in
            switch item.kind {
            case .artist: ArtistDetailView(artist: item)
            case .playlist: PlaylistDetailView(playlist: item)
            default: AlbumDetailView(album: item)
            }
        }
    }
}

// MARK: Album card & shelf

struct AlbumCard: View {
    let album: PlexMetadata
    var showsArtist = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkView(path: album.artworkPath, size: 180)
            VStack(alignment: .leading, spacing: 1) {
                Text(album.title)
                    .font(.subheadline)
                    .lineLimit(1)
                if showsArtist, let artist = album.artistName {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let year = album.year {
                    Text(String(year))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(.rect)
    }
}

/// A titled horizontal row of albums, like Apple Music's Home shelves.
struct AlbumShelf: View {
    let title: LocalizedStringKey
    let albums: [PlexMetadata]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title2.bold())
                .padding(.horizontal)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink(value: album) {
                            AlbumCard(album: album)
                                .frame(width: 160)
                        }
                        .buttonStyle(.pressableCard)
                        .playbackContextMenu(for: album)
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

struct AlbumGrid: View {
    let albums: [PlexMetadata]
    var showsArtist = true

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
            ForEach(albums) { album in
                NavigationLink(value: album) {
                    AlbumCard(album: album, showsArtist: showsArtist)
                }
                .buttonStyle(.pressableCard)
                .playbackContextMenu(for: album)
            }
        }
        .padding(.horizontal)
    }
}

// MARK: Tracks

struct TrackRow: View {
    @Environment(PlayerModel.self) private var player

    let track: PlexMetadata
    /// Album view shows the track number; lists show artwork.
    var showsArtwork = false

    private var isCurrent: Bool { player.current?.id == track.id }

    var body: some View {
        HStack(spacing: 12) {
            if showsArtwork {
                ArtworkView(path: track.artworkPath, size: 44, cornerRadius: 4)
                    .frame(width: 44)
            } else {
                Group {
                    if isCurrent {
                        Image(systemName: "waveform")
                            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                            .foregroundStyle(.tint)
                    } else {
                        Text(track.index.map(String.init) ?? "")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline.monospacedDigit())
                .frame(width: 24)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .lineLimit(1)
                    .foregroundStyle(isCurrent && showsArtwork ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                if showsArtwork || track.originalTitle != nil, let artist = track.artistName {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            DownloadIndicator(track: track)

            if let seconds = track.durationSeconds {
                Text(seconds.minutesSeconds)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
    }
}

/// Play / Shuffle pair under an album, playlist or artist header.
struct PlayShuffleButtons: View {
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Button(action: play) {
                Label("Play", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            Button(action: shuffle) {
                Label("Shuffle", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
        }
        .font(.headline)
        .buttonStyle(.glass)
        .controlSize(.large)
        .foregroundStyle(.tint)
    }
}

extension TimeInterval {
    /// "3:07"
    var minutesSeconds: String {
        Duration.seconds(max(self, 0)).formatted(.time(pattern: .minuteSecond))
    }
}

// MARK: Press feedback

/// Cards shrink slightly while pressed, like Apple Music's tiles.
struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.3), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableCardStyle {
    static var pressableCard: PressableCardStyle { PressableCardStyle() }
}
