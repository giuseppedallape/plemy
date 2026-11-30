import SwiftUI
import PlexKit

enum LibraryDestination: Hashable {
    case playlists, artists, albums, songs, downloaded
}

struct LibraryView: View {
    @Environment(Library.self) private var library
    @State private var recentlyAdded: [PlexMetadata] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    row("Playlists", systemImage: "music.note.list", destination: .playlists)
                    row("Artists", systemImage: "music.microphone", destination: .artists)
                    row("Albums", systemImage: "square.stack", destination: .albums)
                    row("Songs", systemImage: "music.note", destination: .songs)
                    row("Downloaded", systemImage: "arrow.down.circle", destination: .downloaded)
                }
                .padding(.bottom, 28)

                if !recentlyAdded.isEmpty {
                    Text("Recently Added")
                        .font(.title2.bold())
                        .padding(.horizontal)
                        .padding(.bottom, 12)
                    AlbumGrid(albums: recentlyAdded, context: "libraryRecent")
                }
            }
            .padding(.bottom)
        }
        .tabTitle("Library")
        .navigationDestination(for: LibraryDestination.self) { destination in
            switch destination {
            case .playlists: PlaylistsView()
            case .artists: ArtistsView()
            case .albums: AlbumsView()
            case .songs: SongsView()
            case .downloaded: DownloadedView()
            }
        }
        .task {
            recentlyAdded = (try? await library.server.recentlyAddedAlbums(in: library.section, limit: 24)) ?? []
        }
    }

    private func row(_ title: LocalizedStringKey, systemImage: String, destination: LibraryDestination) -> some View {
        NavigationLink(value: destination) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Image(systemName: systemImage)
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: 30)
                    Text(title)
                        .font(.title3)
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 12)
                Divider().padding(.leading, 44)
            }
            .padding(.horizontal)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct AlbumsView: View {
    @Environment(Library.self) private var library

    var body: some View {
        AsyncContent {
            try await library.server.albums(in: library.section)
        } content: { albums in
            ScrollView {
                AlbumGrid(albums: albums, context: "albums")
                    .padding(.vertical)
            }
        }
        .navigationTitle("Albums")
    }
}

struct ArtistsView: View {
    @Environment(Library.self) private var library

    var body: some View {
        AsyncContent {
            try await library.server.artists(in: library.section)
        } content: { artists in
            List {
                ForEach(Self.grouped(artists), id: \.letter) { group in
                    Section(group.letter) {
                        ForEach(group.artists) { artist in
                            PlexLink(item: artist, context: "artists") {
                                HStack(spacing: 12) {
                                    ArtworkView(path: artist.thumb, size: 44, isCircle: true)
                                        .frame(width: 44)
                                        .zoomSourceHere()
                                    Text(artist.title)
                                }
                            }
                            .playbackContextMenu(for: artist)
                        }
                    }
                    .sectionIndexLabel(group.letter)
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("Artists")
    }

    private static func grouped(_ artists: [PlexMetadata]) -> [(letter: String, artists: [PlexMetadata])] {
        let groups = Dictionary(grouping: artists) { artist -> String in
            let first = (artist.titleSort ?? artist.title).prefix(1).uppercased()
            return first.first?.isLetter == true ? first : "#"
        }
        return groups
            .map { (letter: $0.key, artists: $0.value) }
            .sorted { lhs, rhs in
                if lhs.letter == "#" { return false }
                if rhs.letter == "#" { return true }
                return lhs.letter < rhs.letter
            }
    }
}

struct SongsView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    var body: some View {
        AsyncContent {
            try await library.server.tracks(in: library.section)
        } content: { tracks in
            List {
                PlayShuffleButtons {
                    player.play(tracks)
                } shuffle: {
                    player.play(tracks, shuffled: true)
                }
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
        }
        .navigationTitle("Songs")
    }
}
