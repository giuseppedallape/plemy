import SwiftUI
import PlexKit

/// Full-screen player: artwork-tinted background, large cover that shrinks when paused.
struct NowPlayingView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var scrubPosition: TimeInterval?
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(.secondary)
                .frame(width: 40, height: 5)
                .padding(.top, 10)
                .onTapGesture { dismiss() }

            Spacer(minLength: 20)

            ArtworkView(path: player.current?.artworkPath, size: 600, cornerRadius: 12)
                .shadow(color: .black.opacity(0.35), radius: 24, y: 14)
                .scaleEffect(player.isPlaying ? 1 : 0.82)
                .animation(.spring(duration: 0.5, bounce: 0.35), value: player.isPlaying)
                .frame(maxWidth: 520)

            Spacer(minLength: 20)

            VStack(spacing: 28) {
                titleRow
                scrubber
                controls
                RoutePicker(player: player.avPlayer)
                    .frame(width: 44, height: 44)
            }
            .frame(maxWidth: 520)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { background }
        .environment(\.colorScheme, .dark)
        .offset(y: dragOffset)
        .gesture(dismissDrag)
    }

    // MARK: Pieces

    private var titleRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "")
                    .font(.title3.bold())
                    .lineLimit(1)
                Text(player.current?.artistName ?? "")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
    }

    private var scrubber: some View {
        VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { scrubPosition ?? player.elapsed },
                    set: { scrubPosition = $0 }
                ),
                in: 0...max(player.duration, 1)
            ) { editing in
                if !editing, let position = scrubPosition {
                    player.seek(to: position)
                    scrubPosition = nil
                }
            }
            .tint(.white)

            HStack {
                Text((scrubPosition ?? player.elapsed).minutesSeconds)
                Spacer()
                Text("-" + (player.duration - (scrubPosition ?? player.elapsed)).minutesSeconds)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .frame(maxWidth: .infinity)
            }
            .accessibilityLabel(Text("Previous"))

            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 52))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(maxWidth: .infinity)
            }
            .accessibilityLabel(player.isPlaying ? Text("Pause") : Text("Play"))

            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!player.hasNext)
            .accessibilityLabel(Text("Next"))
        }
        .font(.system(size: 34))
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private var background: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height) * 1.3
            ArtworkView(path: player.current?.artworkPath, size: 120, cornerRadius: 0)
                .frame(width: side, height: side)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                .blur(radius: 70)
                .overlay(Color.black.opacity(0.35))
        }
        .ignoresSafeArea()
        .background(.black)
    }

    private var dismissDrag: some Gesture {
        DragGesture()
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
