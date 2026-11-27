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
            .frame(maxHeight: .infinity)

            VStack(spacing: 16) {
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
                controls
                #if os(iOS)
                VolumeSlider()
                #endif
                bottomBar
            }
            .frame(maxWidth: 520)
            .padding(.top, 12)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { background }
        .environment(\.colorScheme, .dark)
        .offset(y: dragOffset)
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
                .frame(maxWidth: 520, maxHeight: .infinity)
                .padding(.top, 12)
            HStack {
                trackTitles(titleFont: .title3.bold(), subtitleFont: .title3)
                Spacer()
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

    private var background: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height) * 1.3
            ArtworkView(path: player.current?.artworkPath, size: 120, cornerRadius: 0)
                .frame(width: side, height: side)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                .blur(radius: 70)
                .overlay(Color.black.opacity(0.38))
                .animation(.easeInOut(duration: 0.6), value: player.current?.artworkPath)
        }
        .ignoresSafeArea()
        .background(.black)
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
