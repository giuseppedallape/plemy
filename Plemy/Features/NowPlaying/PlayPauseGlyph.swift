import SwiftUI

/// The play/pause symbol, or a spinner while playback waits for audio (opening a track,
/// a far seek, a slow network). The spinner only appears after a moment, so the short
/// waits of a normal start or seek don't flicker.
struct PlayPauseGlyph: View {
    @Environment(PlayerModel.self) private var player
    var size: CGFloat

    @State private var showsSpinner = false

    var body: some View {
        ZStack {
            if showsSpinner {
                ProgressView()
                    .controlSize(size > 40 ? .large : .regular)
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            } else {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: size))
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .frame(width: size * 1.2, height: size * 1.2)
        .task(id: player.isPlaying && player.isBuffering) {
            guard player.isPlaying && player.isBuffering else {
                withAnimation(.easeOut(duration: 0.2)) { showsSpinner = false }
                return
            }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { showsSpinner = true }
        }
    }
}
