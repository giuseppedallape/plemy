import SwiftUI
import PlexKit

struct AlbumDetailView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    let album: PlexMetadata

    /// Set by tapping the artist name. A NavigationLink inside a List would render as a
    /// full-width row with a chevron, so the header uses a button + navigationDestination.
    @State private var artistToShow: PlexMetadata?

    /// Everything the page shows. Only the tracks are required; the rest is best effort.
    private struct Page {
        let tracks: [PlexMetadata]
        let details: PlexMetadata?
        let artist: PlexMetadata?
        let quality: AudioQuality?
    }

    var body: some View {
        AsyncContent {
            try await load()
        } content: { page in
            List {
                header(page)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))

                let discs = Dictionary(grouping: page.tracks) { $0.parentIndex ?? 1 }
                ForEach(discs.keys.sorted(), id: \.self) { disc in
                    Section {
                        ForEach(discs[disc] ?? []) { track in
                            Button {
                                player.play(page.tracks, startingAt: page.tracks.firstIndex(of: track) ?? 0)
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

                footer(page)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    DownloadToolbarButton(tracks: page.tracks)
                }
            }
        }
        .playbackToolbarMenu(for: album)
        .navigationDestination(item: $artistToShow) { ArtistDetailView(artist: $0) }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func load() async throws -> Page {
        let server = library.server
        async let details = try? server.metadata(album.ratingKey)
        async let artist: PlexMetadata? = {
            guard let key = album.parentRatingKey else { return nil }
            return try? await server.metadata(key)
        }()
        let tracks = try await server.children(of: album.ratingKey)
        let quality: AudioQuality? = if let first = tracks.first { await library.audioQuality(of: first) } else { nil }
        return Page(tracks: tracks, details: await details, artist: await artist, quality: quality)
    }

    // MARK: Header

    private func header(_ page: Page) -> some View {
        VStack(spacing: 14) {
            ArtworkView(path: album.artworkPath, size: 600, cornerRadius: 10)
                .frame(maxWidth: 280)
                .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
                .padding(.top, 8)

            VStack(spacing: 4) {
                Text(album.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                artistLine(page.artist)

                if let line = genreYearLine(page.details) {
                    Text(line)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                if let quality = page.quality {
                    AudioQualityBadge(quality: quality, showsDetail: true)
                        .padding(.top, 4)
                }
            }

            PlayShuffleButtons {
                player.play(page.tracks)
            } shuffle: {
                player.play(page.tracks, shuffled: true)
            }
            .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func artistLine(_ artist: PlexMetadata?) -> some View {
        if let name = album.artistName {
            if let artist {
                Button(name) { artistToShow = artist }
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .buttonStyle(.borderless)
            } else {
                Text(name)
                    .font(.title3)
                    .foregroundStyle(.tint)
            }
        }
    }

    /// "JAZZ · 1959", like Apple Music.
    private func genreYearLine(_ details: PlexMetadata?) -> String? {
        let genre = (details?.genres ?? album.genres)?.first?.tag
        let year = (details?.year ?? album.year).map(String.init)
        let parts = [genre?.uppercased(), year].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Footer

    private func footer(_ page: Page) -> some View {
        let minutes = Int(page.tracks.compactMap(\.durationSeconds).reduce(0, +) / 60)
        return VStack(alignment: .leading, spacing: 4) {
            if let date = releaseDate(page.details) {
                Text(date, format: .dateTime.day().month(.wide).year())
            }
            Text("\(page.tracks.count) songs, \(minutes) minutes")
            if let studio = page.details?.studio {
                Text(studio)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.top, 8)
    }

    private func releaseDate(_ details: PlexMetadata?) -> Date? {
        guard let raw = details?.originallyAvailableAt ?? album.originallyAvailableAt else { return nil }
        return try? Date(raw, strategy: .iso8601.year().month().day())
    }
}
