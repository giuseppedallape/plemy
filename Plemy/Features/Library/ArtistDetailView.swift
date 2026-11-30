import SwiftUI
import PlexKit
import Translation

/// An artist, Apple Music style: a full-bleed photo fading into the page colour, the name
/// over it, then popular songs, the latest release, the albums and the biography.
struct ArtistDetailView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    let artist: PlexMetadata

    @State private var palette: ArtworkPalette?
    @State private var showsAbout = false
    /// The name moves to the bar once the photo has scrolled away.
    @State private var showsTitle = false
    @State private var page: Page?
    @State private var loadError: String?

    /// Shown when Plex has no photo of the artist (the album we came from, say).
    private let fallbackArtwork: String?

    init(artist: PlexMetadata, fallbackArtwork: String? = nil) {
        self.artist = artist
        self.fallbackArtwork = fallbackArtwork
        _palette = State(initialValue: PaletteCache.shared.immediate(artist.thumb ?? fallbackArtwork))
    }

    private struct Page {
        let albums: [PlexMetadata]
        let popular: [PlexMetadata]
        let details: PlexMetadata?

        var summary: String? {
            guard let text = details?.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
    }

    var body: some View {
        // Photo, name and buttons come from the artist we already have: the page appears
        // whole at once, and the sections fade in below when they arrive.
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                hero
                if let page {
                    if !page.popular.isEmpty {
                        popularSongs(page.popular)
                    }
                    // With a single album, the Albums row already says it all.
                    if page.albums.count > 1, let latest = page.albums.first {
                        latestRelease(latest)
                    }
                    if !page.albums.isEmpty {
                        albums(page.albums)
                    }
                    if let summary = page.summary {
                        about(summary)
                    }
                } else {
                    loadingState
                }
            }
            .padding(.bottom, 32)
            .animation(.easeOut(duration: 0.3), value: page == nil)
        }
        .ignoresSafeArea(edges: .top)
        .scrollEdgeEffectHidden(!showsTitle, for: .top)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .sheet(isPresented: $showsAbout) {
            AboutArtistSheet(artistKey: artist.ratingKey, name: artist.title, summary: summary ?? "", details: page?.details, palette: palette ?? .neutral)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(artist.title)
                    .font(.headline)
                    .opacity(showsTitle ? 1 : 0)
            }
        }
        .toolbarTitleDisplayMode(.inline)
        .playbackToolbarMenu(for: artist)
        .artworkTinted(palette)
        .task {
            if page == nil { await reload() }
        }
        .task(id: heroPath) {
            // Re-run when the hero changes (no photo: the first album's cover, once loaded).
            guard palette == nil else { return }
            palette = await PaletteCache.shared.palette(for: heroPath, library: library)
        }
    }

    /// From the loaded details, or the artist we were given when it carries one.
    private var summary: String? {
        page?.summary ?? artist.summary.flatMap { $0.isEmpty ? nil : $0 }
    }

    @ViewBuilder
    private var loadingState: some View {
        Group {
            if let loadError {
                VStack(spacing: 10) {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Retry") { Task { await reload() } }
                        .buttonStyle(.bordered)
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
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
        let section = library.section
        async let details = try? server.metadata(artist.ratingKey)
        async let popular = (try? server.popularTracks(of: artist.ratingKey, in: section)) ?? []
        let albums = try await server.children(of: artist.ratingKey)
            .sorted { ($0.originallyAvailableAt ?? String($0.year ?? 0)) > ($1.originallyAvailableAt ?? String($1.year ?? 0)) }
        return Page(albums: albums, popular: await popular, details: await details)
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 18) {
            ArtworkView(path: heroPath, size: 440, cornerRadius: 0, showsBorder: false)
                .frame(maxWidth: .infinity)
                // Pull down: the photo stretches instead of leaving a gap.
                .visualEffect { content, proxy in
                    let overscroll = max(proxy.frame(in: .scrollView(axis: .vertical)).minY, 0)
                    return content.scaleEffect(1 + overscroll / max(proxy.size.height, 1), anchor: .bottom)
                }
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.55),
                            .init(color: pageColor.opacity(0.7), location: 0.82),
                            .init(color: pageColor, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .overlay(alignment: .bottom) {
                    Text(artist.title)
                        .font(.system(size: 40, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .shadow(color: .black.opacity(0.25), radius: 8)
                        .padding(.horizontal, 24)
                }
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.frame(in: .scrollView(axis: .vertical)).maxY < 100
                } action: { scrolledPast in
                    withAnimation(.easeInOut(duration: 0.2)) { showsTitle = scrolledPast }
                }
            heroButtons
        }
    }

    /// The artist's photo, else a cover of theirs.
    private var heroPath: String? {
        artist.thumb ?? fallbackArtwork ?? page?.albums.first?.artworkPath
    }

    private var pageColor: Color { (palette ?? .neutral).backgroundColor }

    private var heroButtons: some View {
        HStack(spacing: 28) {
            RoundGlassButton(title: "About", systemImage: "info", diameter: 54) {
                showsAbout = true
            }
            .disabled(summary == nil)
            .opacity(summary == nil ? 0.5 : 1)

            Button {
                playAll(shuffled: false)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(pageColor)
                    .frame(width: 78, height: 78)
                    .background(Circle().fill((palette ?? .neutral).isLight ? Color.black : .white))
                    .contentShape(.circle)
            }
            .buttonStyle(.pressableCard)
            .accessibilityLabel(Text("Play"))

            RoundGlassButton(title: "Shuffle", systemImage: "shuffle", diameter: 54) {
                playAll(shuffled: true)
            }
        }
    }

    // MARK: Sections

    private func popularSongs(_ tracks: [PlexMetadata]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Top Songs")
            ForEach(Array(tracks.prefix(5).enumerated()), id: \.element.id) { index, track in
                HStack(spacing: 4) {
                    Button {
                        player.play(Array(tracks), startingAt: index)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(path: track.artworkPath, size: 48, cornerRadius: 6)
                                .frame(width: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .lineLimit(1)
                                    .foregroundStyle(player.current?.id == track.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                Text(Self.albumLine(track))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    Menu {
                        PlaybackMenu(item: track)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("More"))
                }
                .padding(.vertical, 4)
                .playbackContextMenu(for: track)
                if index < min(tracks.count, 5) - 1 {
                    Divider().padding(.leading, 60)
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func latestRelease(_ album: PlexMetadata) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Latest Release")
            NavigationLink(value: album) {
                HStack(spacing: 14) {
                    ArtworkView(path: album.artworkPath, size: 110, cornerRadius: 8)
                        .frame(width: 110)
                        .zoomSource(album.ratingKey)
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 3) {
                        if let date = releaseDate(album) {
                            Text(date, format: .dateTime.day().month(.wide).year())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                        }
                        Text(album.title)
                            .font(.headline)
                            .lineLimit(2)
                        if let count = album.leafCount {
                            Text("\(count) songs")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
            }
            .buttonStyle(.plain)
            .playbackContextMenu(for: album)
        }
        .padding(.horizontal, 20)
    }

    private func albums(_ albums: [PlexMetadata]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Albums")
                .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink(value: album) {
                            AlbumCard(album: album, showsArtist: false)
                                .frame(width: 160)
                        }
                        .buttonStyle(.pressableCard)
                        .playbackContextMenu(for: album)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }

    private func about(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("About \(artist.title)")
            Button {
                showsAbout = true
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(summary)
                        .lineLimit(5)
                        .multilineTextAlignment(.leading)
                    Text("More")
                        .fontWeight(.semibold)
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
    }

    /// "Album · 2018"
    private static func albumLine(_ track: PlexMetadata) -> String {
        var parts: [String] = []
        if let album = track.parentTitle { parts.append(album) }
        if let year = track.parentYear { parts.append(String(year)) }
        return parts.joined(separator: " · ")
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.title2.bold())
    }

    private func releaseDate(_ album: PlexMetadata) -> Date? {
        guard let raw = album.originallyAvailableAt else { return nil }
        return try? Date(raw, strategy: .iso8601.year().month().day())
    }

    private func playAll(shuffled: Bool) {
        Task {
            guard let tracks = try? await library.server.allTracks(of: artist.ratingKey) else { return }
            player.play(tracks, shuffled: shuffled)
        }
    }
}

/// The full biography, with genres when Plex has them, in the artist page's colours.
/// Plex writes biographies in English: a button translates them on the device.
private struct AboutArtistSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    let artistKey: String
    let name: String
    let summary: String
    let details: PlexMetadata?
    /// Set explicitly: the sheet would otherwise inherit the page's light text but get
    /// the system's light background once pulled up, and the text would vanish.
    let palette: ArtworkPalette

    @State private var sourceLanguage: Locale.Language?
    @State private var translation: String?
    @State private var showsTranslation = false
    @State private var translationConfig: TranslationSession.Configuration?

    private var cacheKey: String { "bio-\(artistKey)" }
    private var paragraphs: [String] {
        summary.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let genres = details?.genres, !genres.isEmpty {
                        Text(genres.map(\.tag).joined(separator: " · "))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if showsTranslation, translation == nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }
                    Text(showsTranslation ? (translation ?? summary) : summary)
                        .textSelection(.enabled)
                        .opacity(showsTranslation && translation == nil ? 0.4 : 1)
                        .contentTransition(.opacity)
                }
                .padding()
            }
            .navigationTitle(name)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                if sourceLanguage != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.3)) { showsTranslation.toggle() }
                            if showsTranslation, translation == nil, let sourceLanguage {
                                translationConfig = .init(source: sourceLanguage, target: TranslationSupport.target)
                            }
                        } label: {
                            Label(showsTranslation ? "Show Original" : "Translate", systemImage: "translate")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .task {
            if let cached = library.translations[cacheKey]?[0] { translation = cached }
            sourceLanguage = await TranslationSupport.sourceLanguage(of: summary)
        }
        .translationTask(translationConfig) { session in
            let pieces = Dictionary(uniqueKeysWithValues: paragraphs.enumerated().map { ($0.offset, $0.element) })
            let translated = await TranslationSupport.translate(pieces, with: session)
            guard !translated.isEmpty else { return }
            let text = pieces.keys.sorted().map { translated[$0] ?? pieces[$0] ?? "" }.joined(separator: "\n\n")
            library.translations[cacheKey] = [0: text]
            withAnimation(.easeInOut(duration: 0.3)) { translation = text }
        }
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .tint(palette.isLight ? Color.black : Color.white)
        .presentationBackground(palette.backgroundColor)
        .presentationDetents([.medium, .large])
    }
}
