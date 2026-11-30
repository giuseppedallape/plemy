import SwiftUI
import PlexKit

/// Full-screen player in the spirit of Apple Music.
///
/// Two layouts share the transport controls at the bottom:
/// - **Artwork**: large cover that relaxes (shrinks) when paused.
/// - **Queue**: the cover flies into a compact header and Up Next takes the space.
struct NowPlayingView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(Library.self) private var library: Library?
    @Environment(\.dismiss) private var dismiss

    private enum Panel {
        case artwork, queue
    }

    @State private var panel: Panel = .artwork
    @State private var dragOffset: CGFloat = 0
    @State private var nextTaps = 0
    @State private var previousTaps = 0
    @State private var quality: AudioQuality?
    @State private var palette: ArtworkPalette?
    @Namespace private var namespace

    var body: some View {
        VStack(spacing: 0) {
            grabber

            Group {
                switch panel {
                case .artwork: artworkLayout
                case .queue: queueLayout
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)

            // Spare height is shared out between the groups, so the cover stays on top
            // and the controls breathe, like Apple Music.
            VStack(spacing: 0) {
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
                Spacer(minLength: 12)
                controls
                Spacer(minLength: 12)
                #if os(iOS)
                VolumeSlider()
                Spacer(minLength: 12)
                #endif
                bottomBar
            }
            .frame(maxWidth: 520, maxHeight: panel == .artwork ? 330 : nil)
            .fixedSize(horizontal: false, vertical: panel == .queue)
            .padding(.top, 12)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { background }
        .environment(\.colorScheme, .dark)
        .offset(y: dragOffset)
        .task(id: player.current?.artworkPath) {
            let path = player.current?.artworkPath
            if let cached = PaletteCache.shared.cached(path) {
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
    }

    // MARK: Layouts

    private var grabber: some View {
        Capsule()
            .fill(.secondary)
            .frame(width: 40, height: 5)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .onTapGesture { dismiss() }
            .gesture(dismissDrag)
            .accessibilityLabel(Text("Close"))
            .accessibilityAddTraits(.isButton)
    }

    private var artworkLayout: some View {
        VStack(spacing: 20) {
            // Takes all the room left, staying square: smaller phones get a smaller
            // cover instead of squeezing the controls.
            ArtworkView(path: player.current?.artworkPath, size: 600, cornerRadius: 12)
                .matchedGeometryEffect(id: "artwork", in: namespace)
                .shadow(color: .black.opacity(player.isPlaying ? 0.4 : 0.2), radius: player.isPlaying ? 28 : 14, y: 14)
                .scaleEffect(player.isPlaying ? 1 : 0.8)
                .animation(.spring(duration: 0.55, bounce: 0.3), value: player.isPlaying)
                .frame(maxWidth: 520)
                .padding(.top, 10)
            HStack(spacing: 4) {
                trackTitles(titleFont: .title3.bold(), subtitleFont: .title3)
                Spacer(minLength: 8)
                trackActions
            }
            .frame(maxWidth: 520)
        }
        .contentShape(.rect)
        .gesture(dismissDrag)
    }

    private var queueLayout: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ArtworkView(path: player.current?.artworkPath, size: 120, cornerRadius: 8)
                    .matchedGeometryEffect(id: "artwork", in: namespace)
                    .frame(width: 64)
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                trackTitles(titleFont: .headline, subtitleFont: .subheadline)
                Spacer()
            }
            .padding(.top, 8)
            .contentShape(.rect)
            .gesture(dismissDrag)

            QueuePanel()
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
        .frame(maxWidth: 520)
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
                    .foregroundStyle(panel == .queue ? AnyShapeStyle(.black) : AnyShapeStyle(.secondary))
                    .background {
                        if panel == .queue {
                            Circle().fill(.primary.opacity(0.85))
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

    /// The cover's colours in a slowly drifting mesh, like Apple Music (still while paused).
    private var background: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !player.isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let drift = { (speed: Double, phase: Double) in Float(sin(t / speed + phase) * 0.12) }
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0, 0], [0.5 + drift(9, 0), 0], [1, 0],
                    [0, 0.5 + drift(11, 1)], [0.5 + drift(7, 2), 0.5 + drift(8, 3)], [1, 0.5 + drift(10, 4)],
                    [0, 1], [0.5 + drift(12, 5), 1], [1, 1],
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

    /// Swipe down to close. Attached to the header areas only, so it never
    /// fights the queue list's scrolling or the scrubber.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                dragOffset = max(value.translation.height, 0)
            }
            .onEnded { value in
                if value.translation.height > 140 || value.predictedEndTranslation.height > 400 {
                    dismiss()
                } else {
                    withAnimation(.spring) { dragOffset = 0 }
                }
            }
    }
}
