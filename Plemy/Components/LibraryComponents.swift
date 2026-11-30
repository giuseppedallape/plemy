import SwiftUI
import PlexKit

// MARK: Navigation

extension View {
    /// Routes any `PlexMetadata` navigation value to its detail screen.
    func plexDestinations() -> some View {
        navigationDestination(for: PlexPage.self) { page in
            PlexDetail(item: page.item)
                .zoomDestination(page.zoomID)
        }
        .navigationDestination(for: PlexMetadata.self) { item in
            PlexDetail(item: item)
        }
        .navigationDestination(for: ArtistPage.self) { page in
            ArtistDetailView(artist: page.artist, fallbackArtwork: page.fallbackArtwork)
        }
    }
}

/// The page for an artist, playlist or album.
private struct PlexDetail: View {
    let item: PlexMetadata

    var body: some View {
        switch item.kind {
        case .artist: ArtistDetailView(artist: item)
        case .playlist: PlaylistDetailView(playlist: item)
        default: AlbumDetailView(album: item)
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
                .zoomSourceHere()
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
    /// Unique on the screen: where pages zoom out of (see `PlexLink`).
    let context: String
    let albums: [PlexMetadata]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title2.bold())
                .padding(.horizontal)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in
                        PlexLink(item: album, context: context) {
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
    var context = "grid"

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
            ForEach(albums) { album in
                PlexLink(item: album, context: context) {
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
    /// Album pages leave it out, like Apple Music (the total is in the footer).
    var showsDuration = true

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

            if showsDuration, let seconds = track.durationSeconds {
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

/// A track in an album or playlist page: tap to play the list from it, "…" for the
/// playback actions. Clear background, for pages tinted by their cover.
struct TrackListRow: View {
    @Environment(PlayerModel.self) private var player

    let track: PlexMetadata
    let tracks: [PlexMetadata]
    var showsArtwork = false

    var body: some View {
        HStack(spacing: 4) {
            Button {
                player.play(tracks, startingAt: tracks.firstIndex(of: track) ?? 0)
            } label: {
                TrackRow(track: track, showsArtwork: showsArtwork, showsDuration: false)
            }
            .buttonStyle(.plain)

            Menu {
                PlaybackMenu(item: track)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("More"))
        }
        .playbackContextMenu(for: track)
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(.primary.opacity(0.15))
    }
}

/// Apple Music's page header buttons: a round glass button…
struct RoundGlassButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var diameter: CGFloat = 50
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .frame(width: diameter, height: diameter)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(Text(title))
    }
}

/// …and the solid "Play" capsule between them, filled with the page's contrast colour
/// and lettered in the page colour.
struct PlayCapsuleButton: View {
    var title: LocalizedStringKey = "Play"
    var systemImage = "play.fill"
    let palette: ArtworkPalette?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle((palette ?? .neutral).backgroundColor)
                .frame(minWidth: 150, minHeight: 50)
                .padding(.horizontal, 12)
                .background(Capsule().fill((palette ?? .neutral).isLight ? Color.black : .white))
                .contentShape(.capsule)
        }
        .buttonStyle(.pressableCard)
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
