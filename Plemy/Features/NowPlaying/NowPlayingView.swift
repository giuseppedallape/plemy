import SwiftUI
import PlexKit
import Translation

/// Full-screen player, laid out like Apple Music.
///
/// It zooms out of the mini player and back into it (the system zoom transition, so a
/// swipe down anywhere closes it). Three layouts share the transport controls:
/// - **Artwork**: a cover wider than the controls column; it relaxes when paused.
/// - **Lyrics**: the cover flies into a compact header; timed lyrics follow the song,
///   with an on-device translation under each line on request.
/// - **Queue**: same header; scrolling the list hides the controls to give it the
///   whole screen.
struct NowPlayingView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(Library.self) private var library: Library?
    @Environment(\.dismiss) private var dismiss

    private enum Panel {
        case artwork, lyrics, queue
    }

    @State private var panel: Panel = .artwork
    /// The queue list is scrolled: controls and header step aside.
    @State private var queueExpanded = false
    @State private var nextTaps = 0
    @State private var previousTaps = 0
    @State private var quality: AudioQuality?
    @State private var showsSignalPath = false
    @State private var palette: ArtworkPalette?

    /// Lyrics of the current track: nil while loading, `.some(nil)` when it has none.
    @State private var lyrics: Lyrics??
    /// The lyrics' language when it isn't the user's (nil: nothing to translate).
    @State private var lyricsLanguage: Locale.Language?
    @State private var lyricsTranslations: [Int: String] = [:]
    @State private var translationConfig: TranslationSession.Configuration?
    /// Remembered between songs and launches.
    @AppStorage("lyrics.translate") private var translatesLyrics = false
    @Namespace private var namespace

    /// The presenter passes the colours it already has, so the player zooms open in colour.
    init(palette: ArtworkPalette? = nil) {
        _palette = State(initialValue: palette)
    }


    var body: some View {
        // Every element sits where Apple Music puts it, as a fraction of the screen
        // height (measured on its player), so proportions hold on every iPhone.
        GeometryReader { proxy in
            let size = proxy.size
            let column = min(size.width * 0.834, 520)      // title and controls
            let cover = min(size.width * 0.876, size.height * 0.405, 560)

            ZStack(alignment: .top) {
                grabber
                    .position(x: size.width / 2, y: size.height * 0.066)

                switch panel {
                case .artwork:
                    ArtworkView(path: player.current?.artworkPath, size: 600, cornerRadius: 12)
                        .matchedGeometryEffect(id: "artwork", in: namespace)
                        .frame(width: cover, height: cover)
                        .shadow(color: .black.opacity(player.isPlaying ? 0.35 : 0.2), radius: player.isPlaying ? 26 : 12, y: 12)
                        .scaleEffect(player.isPlaying ? 1 : 0.76)
                        .animation(.spring(duration: 0.55, bounce: 0.3), value: player.isPlaying)
                        .position(x: size.width / 2, y: size.height * 0.095 + cover / 2)

                    HStack(spacing: 4) {
                        trackTitles(titleFont: .title2.weight(.semibold), subtitleFont: .title3)
                        Spacer(minLength: 8)
                        trackActions
                    }
                    .frame(width: column)
                    .position(x: size.width / 2, y: size.height * 0.575)

                case .lyrics:
                    lyricsLayout
                        .frame(width: min(size.width * 0.876, 560))
                        .frame(height: size.height * 0.53, alignment: .top)
                        .position(x: size.width / 2, y: size.height * 0.095 + size.height * 0.265)

                case .queue:
                    queueLayout
                        .frame(width: min(size.width * 0.876, 560))
                        .frame(height: queueExpanded ? size.height * 0.86 : size.height * 0.52, alignment: .top)
                        .position(x: size.width / 2, y: size.height * 0.095 + (queueExpanded ? size.height * 0.43 : size.height * 0.26))
                }

                if !(panel == .queue && queueExpanded) {
                    transport(column: column, height: size.height)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .background { background }
        // Also the presentation's own background, so the zoom never shows white.
        .presentationBackground { background }
        .environment(\.colorScheme, .dark)
        .animation(.spring(duration: 0.45, bounce: 0.12), value: queueExpanded)
        .task(id: player.current?.artworkPath) {
            let path = player.current?.artworkPath
            if let cached = PaletteCache.shared.immediate(path) {
                palette = cached
            } else if let loaded = await PaletteCache.shared.palette(for: path, library: library) {
                palette = loaded
            }
        }
        .task(id: player.current?.ratingKey) {
            guard let track = player.current else { return }
            let loaded = if let library { await library.audioQuality(of: track) } else { track.audioQuality }
            withAnimation { quality = loaded }
        }
        .task(id: player.current?.ratingKey) { await loadLyrics() }
        .onChange(of: translatesLyrics) { _, _ in requestTranslationIfNeeded() }
        .translationTask(translationConfig) { session in
            let key = player.current?.ratingKey
            guard case let .some(.some(lyrics)) = lyrics else { return }
            let pieces = Dictionary(uniqueKeysWithValues: lyrics.lines.map { ($0.id, $0.text) })
            let translated = await TranslationSupport.translate(pieces, with: session)
            guard key == player.current?.ratingKey, !translated.isEmpty else { return }
            if let key { library?.translations[key] = translated }
            withAnimation(.easeOut(duration: 0.3)) { lyricsTranslations = translated }
        }
        .onChange(of: panel) { _, newPanel in
            queueExpanded = false
            // Opening the lyrics retries a song that had none a moment ago.
            if newPanel == .lyrics, lyrics == .some(nil) {
                Task { await loadLyrics() }
            }
        }
    }

    // MARK: Lyrics

    private func loadLyrics() async {
        lyrics = nil
        lyricsLanguage = nil
        lyricsTranslations = [:]
        guard let track = player.current, let library else {
            lyrics = .some(nil)
            return
        }
        let loaded = await library.lyrics(for: track)
        guard track.ratingKey == player.current?.ratingKey else { return }
        withAnimation(.easeOut(duration: 0.25)) { lyrics = .some(loaded) }
        if let cached = library.translations[track.ratingKey] { lyricsTranslations = cached }
        if let loaded {
            let text = loaded.lines.map(\.text).joined(separator: "\n")
            lyricsLanguage = await TranslationSupport.sourceLanguage(of: text)
            requestTranslationIfNeeded()
        }
    }

    /// Starts a translation when it's wanted, possible, and not done yet for this song.
    private func requestTranslationIfNeeded() {
        guard translatesLyrics, let lyricsLanguage, lyricsTranslations.isEmpty else { return }
        if translationConfig?.source == lyricsLanguage {
            translationConfig?.invalidate()
        } else {
            translationConfig = .init(source: lyricsLanguage, target: TranslationSupport.target)
        }
    }

    private var lyricsLayout: some View {
        VStack(alignment: .leading, spacing: 8) {
            compactHeader

            ZStack(alignment: .bottomLeading) {
                switch lyrics {
                case .some(.some(let lyrics)):
                    LyricsView(
                        lyrics: lyrics,
                        elapsed: player.elapsed,
                        translations: translatesLyrics ? lyricsTranslations : nil
                    ) { player.seek(to: $0) }
                case .some(.none):
                    Text("No lyrics for this song")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .none:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if lyricsLanguage != nil {
                    translateButton
                        .padding(.bottom, 4)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// Shows or hides the translation under each line.
    private var translateButton: some View {
        Button {
            withAnimation(.easeOut(duration: 0.3)) { translatesLyrics.toggle() }
        } label: {
            Image(systemName: "translate")
                .font(.title3.weight(.semibold))
                .frame(width: 48, height: 48)
                .foregroundStyle(translatesLyrics ? AnyShapeStyle(pageColor) : AnyShapeStyle(.primary))
                .background {
                    Circle().fill(translatesLyrics ? AnyShapeStyle(.primary.opacity(0.85)) : AnyShapeStyle(.primary.opacity(0.16)))
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Translate Lyrics"))
        .accessibilityAddTraits(translatesLyrics ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: translatesLyrics)
    }

    // MARK: Layouts

    private var grabber: some View {
        Capsule()
            .fill(.secondary)
            .frame(width: 40, height: 5)
            .frame(width: 120, height: 30)
            .contentShape(.rect)
            .onTapGesture { dismiss() }
            .accessibilityLabel(Text("Close"))
            .accessibilityAddTraits(.isButton)
    }

    /// Small cover, titles, star and "…": the top of the lyrics and queue layouts.
    private var compactHeader: some View {
        HStack(spacing: 14) {
            ArtworkView(path: player.current?.artworkPath, size: 120, cornerRadius: 8)
                .matchedGeometryEffect(id: "artwork", in: namespace)
                .frame(width: 72)
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
            trackTitles(titleFont: .headline, subtitleFont: .subheadline)
            Spacer(minLength: 4)
            trackActions
        }
    }

    /// Compact header, then the queue (which can take the whole screen when scrolled).
    private var queueLayout: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !queueExpanded {
                compactHeader
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            QueuePanel(isExpanded: $queueExpanded)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    /// Progress, transport, volume and the bottom row at Apple Music's heights.
    private func transport(column: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            PlaybackScrubber(elapsed: player.elapsed, duration: player.duration) {
                // Tap: the signal path.
                Button { showsSignalPath = true } label: {
                    if let delivered = player.currentDeliveredQuality, delivered != .original {
                        StreamQualityBadge(quality: delivered)
                    } else if let quality {
                        AudioQualityBadge(quality: quality)
                    }
                }
                .buttonStyle(.plain)
                .transition(.opacity)
                .accessibilityHint(Text("Shows the signal path"))
            } onSeek: {
                player.seek(to: $0)
            }
            .frame(width: column)
            .position(x: column / 2, y: height * 0.663)

            controls
                .frame(width: column)
                .position(x: column / 2, y: height * 0.753)

            #if os(iOS)
            VolumeSlider()
                .frame(width: column)
                .position(x: column / 2, y: height * 0.86)
            #endif

            bottomBar
                .frame(width: column)
                .position(x: column / 2, y: height * 0.925)
        }
        .frame(width: column, height: height)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $showsSignalPath) {
            // Set explicitly: the sheet inherits the player's dark scheme but would get
            // the system's light background, white at first and black once pulled up.
            SignalPathView(quality: quality)
                .scrollContentBackground(.hidden)
                .environment(\.colorScheme, .dark)
                .presentationBackground(pageColor.mix(with: .black, by: 0.45))
                .presentationDetents([.medium, .large])
        }
    }

    private func trackTitles(titleFont: Font, subtitleFont: Font) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(player.current?.title ?? "")
                .font(titleFont)
                .lineLimit(1)
            Text(player.current?.artistName ?? "")
                .font(subtitleFont)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentTransition(.opacity)
        .animation(.easeInOut(duration: 0.25), value: player.currentID)
    }

    /// Star (favourite in Plex) and the track's "…" menu, beside the title.
    @ViewBuilder
    private var trackActions: some View {
        if let track = player.current {
            if let library {
                let favorite = library.isFavorite(track)
                Button {
                    library.toggleFavorite(track)
                } label: {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .font(.title2)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(weight: .light), trigger: favorite)
                .accessibilityLabel(favorite ? Text("Remove from Favorites") : Text("Add to Favorites"))
            }
            Menu {
                PlaybackMenu(item: track)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title2.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("More"))
        }
    }

    // MARK: Transport

    private var controls: some View {
        HStack(spacing: 0) {
            Button {
                previousTaps += 1
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .symbolEffect(.bounce.down, value: previousTaps)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .contentShape(.rect)
            }
            .accessibilityLabel(Text("Previous"))

            Button { player.togglePlayPause() } label: {
                PlayPauseGlyph(size: 54)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .contentShape(.rect)
            }
            .accessibilityLabel(player.isPlaying ? Text("Pause") : Text("Play"))
            .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)

            Button {
                nextTaps += 1
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .symbolEffect(.bounce.down, value: nextTaps)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .contentShape(.rect)
            }
            .disabled(!player.hasNext)
            .accessibilityLabel(Text("Next"))
        }
        .font(.system(size: 34))
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    /// Lyrics, AirPlay, Up Next.
    private var bottomBar: some View {
        HStack {
            panelButton(.lyrics, systemImage: "quote.bubble", label: "Lyrics")
            Spacer()
            RoutePicker()
                .frame(width: 44, height: 44)
            Spacer()
            panelButton(.queue, systemImage: "list.bullet", label: "Up Next")
        }
    }

    /// Opens a panel, or goes back to the cover when it's already open.
    private func panelButton(_ target: Panel, systemImage: String, label: LocalizedStringKey) -> some View {
        let isOn = panel == target
        return Button {
            withAnimation(.spring(duration: 0.5, bounce: 0.18)) {
                panel = isOn ? .artwork : target
            }
        } label: {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(isOn ? AnyShapeStyle(pageColor) : AnyShapeStyle(.secondary))
                .background {
                    if isOn {
                        Circle().fill(.secondary)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: isOn)
    }

    // MARK: Background & dismissal

    private var pageColor: Color { (palette ?? .neutral).backgroundColor }

    /// The cover's colours in a mesh whose points wander slowly (tens of seconds per
    /// cycle), so the colours drift and blend like Apple Music. Still while paused.
    private var background: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !player.isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let drift = { (period: Double, phase: Double) in Float(sin(t * 2 * .pi / period + phase) * 0.22) }
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0, 0], [0.5 + drift(37, 0), 0], [1, 0],
                    [0, 0.5 + drift(43, 1)], [0.5 + drift(29, 2), 0.5 + drift(31, 3)], [1, 0.5 + drift(41, 4)],
                    [0, 1], [0.5 + drift(47, 5), 1], [1, 1],
                ],
                colors: meshColors
            )
        }
        .overlay(Color.black.opacity(0.12))
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: palette)
    }

    /// Corners from the cover's quadrants, edges blended, the dominant colour in the middle.
    private var meshColors: [Color] {
        guard let palette else { return Array(repeating: Color(white: 0.18), count: 9) }
        let c = palette.cornerColors
        let center = palette.backgroundColor.mix(with: .black, by: 0.25)
        return [
            c[0], c[0].mix(with: c[1], by: 0.5), c[1],
            c[0].mix(with: c[2], by: 0.5), center, c[1].mix(with: c[3], by: 0.5),
            c[2], c[2].mix(with: c[3], by: 0.5), c[3],
        ]
    }
}
