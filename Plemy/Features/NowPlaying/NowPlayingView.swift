import SwiftUI
import PlexKit

/// Full-screen player, laid out like Apple Music.
///
/// It zooms out of the mini player and back into it (the system zoom transition, so a
/// swipe down anywhere closes it). Two layouts share the transport controls:
/// - **Artwork**: a cover wider than the controls column; it relaxes when paused.
/// - **Queue**: the cover flies into a compact header; scrolling the list hides the
///   controls to give it the whole screen.
struct NowPlayingView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(Library.self) private var library: Library?
    @Environment(\.dismiss) private var dismiss

    private enum Panel {
        case artwork, queue
    }

    @State private var panel: Panel = .artwork
    /// The queue list is scrolled: controls and header step aside.
    @State private var queueExpanded = false
    @State private var nextTaps = 0
    @State private var previousTaps = 0
    @State private var quality: AudioQuality?
    @State private var palette: ArtworkPalette?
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
        .onChange(of: panel) { _, _ in queueExpanded = false }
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

    /// Compact header, then the queue (which can take the whole screen when scrolled).
    private var queueLayout: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !queueExpanded {
                HStack(spacing: 14) {
                    ArtworkView(path: player.current?.artworkPath, size: 120, cornerRadius: 8)
                        .matchedGeometryEffect(id: "artwork", in: namespace)
                        .frame(width: 72)
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                    trackTitles(titleFont: .headline, subtitleFont: .subheadline)
                    Spacer(minLength: 4)
                    trackActions
                }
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
                if let delivered = player.currentDeliveredQuality, delivered != .original {
                    StreamQualityBadge(quality: delivered)
                        .transition(.opacity)
                } else if let quality {
                    AudioQualityBadge(quality: quality)
                        .transition(.opacity)
                }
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
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 54))
                    .contentTransition(.symbolEffect(.replace.downUp))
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

    /// Lyrics will take the left slot; AirPlay stays centered meanwhile.
    private var bottomBar: some View {
        HStack {
            Color.clear.frame(width: 44, height: 44)
            Spacer()
            RoutePicker(player: player.avPlayer)
                .frame(width: 44, height: 44)
            Spacer()
            Button {
                withAnimation(.spring(duration: 0.5, bounce: 0.18)) {
                    panel = panel == .queue ? .artwork : .queue
                }
            } label: {
                Image(systemName: "list.bullet")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(panel == .queue ? AnyShapeStyle(pageColor) : AnyShapeStyle(.secondary))
                    .background {
                        if panel == .queue {
                            Circle().fill(.secondary)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Up Next"))
            .accessibilityAddTraits(panel == .queue ? .isSelected : [])
            .sensoryFeedback(.selection, trigger: panel)
        }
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
