import SwiftUI
import PlexKit

/// An album, Apple Music style: the page takes the cover's colour, one big Play
/// between Shuffle and Download, and the tracks with a "…" menu each.
struct AlbumDetailView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    let album: PlexMetadata

    /// The artist name is a button (a NavigationLink inside a List would render as a
    /// full-width row with a chevron) that pushes onto the tab's path.
    @Environment(\.openPage) private var openPage
    @State private var palette: ArtworkPalette?
    @State private var page: Page?
    @State private var loadError: String?

    init(album: PlexMetadata) {
        self.album = album
        // Seen before: the page opens already in colour.
        _palette = State(initialValue: PaletteCache.shared.immediate(album.artworkPath))
    }

    /// Everything the page shows. Only the tracks are required; the rest is best effort.
    private struct Page {
        let tracks: [PlexMetadata]
        let details: PlexMetadata?
        let artist: PlexMetadata?
        let quality: AudioQuality?
    }

    var body: some View {
        // The header is built from the album we already have, so the page appears whole
        // and in colour at once; only the tracks arrive after.
        List {
            header
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 18, trailing: 20))
                .listRowBackground(Color.clear)

            if let page {
                let discs = Dictionary(grouping: page.tracks) { $0.parentIndex ?? 1 }
                ForEach(discs.keys.sorted(), id: \.self) { disc in
                    Section {
                        ForEach(discs[disc] ?? []) { track in
                            trackRow(track, in: page.tracks)
                        }
                    } header: {
                        if discs.count > 1 {
                            Text("Disc \(disc)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                footer(page)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                loadingRow
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .animation(.easeOut(duration: 0.25), value: page == nil)
        .playbackToolbarMenu(for: album)
        // After the toolbar, so its buttons get the page's colours too.
        .artworkTinted(palette)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            if page == nil { await reload() }
        }
        .task {
            if palette == nil {
                palette = await PaletteCache.shared.palette(for: album.artworkPath, library: library)
            }
            // The artist is one tap away: have its photo and colours ready.
            _ = await PaletteCache.shared.palette(for: album.parentThumb, library: library)
        }
    }

    @ViewBuilder
    private var loadingRow: some View {
        if let loadError {
            VStack(spacing: 10) {
                Text(loadError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry") { Task { await reload() } }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        }
    }

    private func reload() async {
        loadError = nil
        do {
            page = try await load()
        } catch {
            loadError = error.localizedDescription
        }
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

    private var header: some View {
        VStack(spacing: 16) {
            ArtworkView(path: album.artworkPath, size: 600, cornerRadius: 12)
                .frame(maxWidth: 270)
                .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
                .padding(.top, 4)

            VStack(spacing: 3) {
                Text(album.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                artistLine(page?.artist)
                infoLine
                    .padding(.top, 3)
            }

            HStack(spacing: 18) {
                RoundGlassButton(title: "Shuffle", systemImage: "shuffle") {
                    if let page { player.play(page.tracks, shuffled: true) }
                }
                PlayCapsuleButton(palette: palette) {
                    if let page { player.play(page.tracks) }
                }
                if let page {
                    DownloadToolbarButton(tracks: page.tracks, diameter: 50)
                } else {
                    RoundGlassButton(title: "Download", systemImage: "arrow.down") {}
                        .disabled(true)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func artistLine(_ artist: PlexMetadata?) -> some View {
        if let name = album.artistName {
            // Tappable at once: if the artist's details haven't arrived yet, fetch them
            // on tap rather than ignoring it.
            Button(name) {
                Task {
                    var target = artist
                    if target == nil, let key = album.parentRatingKey {
                        target = try? await library.server.metadata(key)
                    }
                    if let target {
                        openPage(ArtistPage(artist: target, fallbackArtwork: album.artworkPath))
                    }
                }
            }
            .buttonStyle(.borderless)
            .disabled(album.parentRatingKey == nil && artist == nil)
            .font(.title3)
            .foregroundStyle(.primary.opacity(0.72))
            .multilineTextAlignment(.center)
        }
    }

    /// "Jazz · 1959 · ⌇ Hi-Res Lossless", like Apple Music.
    private var infoLine: some View {
        let genre = (page?.details?.genres ?? album.genres)?.first?.tag
        let year = (page?.details?.year ?? album.year).map(String.init)
        let parts = [genre, year].compactMap(\.self)
        let quality = page?.quality?.isLossless == true ? page?.quality : nil
        return HStack(spacing: 5) {
            if !parts.isEmpty {
                Text(parts.joined(separator: " · "))
            }
            if let quality {
                if !parts.isEmpty { Text("·") }
                Image(systemName: "waveform")
                Text(quality.isHiRes ? "Hi-Res Lossless" : "Lossless")
            }
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    // MARK: Tracks

    private func trackRow(_ track: PlexMetadata, in tracks: [PlexMetadata]) -> some View {
        HStack(spacing: 4) {
            Button {
                player.play(tracks, startingAt: tracks.firstIndex(of: track) ?? 0)
            } label: {
                TrackRow(track: track, showsDuration: false)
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

    // MARK: Footer

    private func footer(_ page: Page) -> some View {
        let minutes = Int(page.tracks.compactMap(\.durationSeconds).reduce(0, +) / 60)
        return VStack(alignment: .leading, spacing: 4) {
            if let date = releaseDate(page.details) {
                Text(date, format: .dateTime.day().month(.wide).year())
            }
            Text("\(page.tracks.count) songs, \(minutes) minutes")
            if let quality = page.quality {
                Text([quality.codec.uppercased(), quality.detailText].compactMap(\.self).joined(separator: " · "))
            }
            if let studio = page.details?.studio {
                Text(studio)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.top, 8)
        .padding(.bottom, 24)
    }

    private func releaseDate(_ details: PlexMetadata?) -> Date? {
        guard let raw = details?.originallyAvailableAt ?? album.originallyAvailableAt else { return nil }
        return try? Date(raw, strategy: .iso8601.year().month().day())
    }
}
