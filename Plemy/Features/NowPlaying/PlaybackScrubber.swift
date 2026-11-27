import SwiftUI

/// Playback progress: an `ElasticBar` with elapsed/remaining time and a center slot.
/// Seeks once, on release.
struct PlaybackScrubber<Center: View>: View {
    let elapsed: TimeInterval
    let duration: TimeInterval
    /// Shown between the time labels (the audio quality badge).
    @ViewBuilder var center: () -> Center
    let onSeek: (TimeInterval) -> Void

    /// Progress (0…1) while dragging; `nil` when idle.
    @State private var dragProgress: Double?

    private var isDragging: Bool { dragProgress != nil }

    private var playbackProgress: Double {
        guard duration > 0 else { return 0 }
        return min(max(elapsed / duration, 0), 1)
    }

    private var shownTime: TimeInterval { (dragProgress ?? playbackProgress) * duration }

    var body: some View {
        VStack(spacing: 6) {
            ElasticBar(value: playbackProgress, dragValue: $dragProgress, onCommit: { progress in
                onSeek(progress * duration)
            })

            ZStack {
                HStack {
                    Text(shownTime.minutesSeconds)
                    Spacer()
                    Text("-" + max(duration - shownTime, 0).minutesSeconds)
                }
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(isDragging ? .primary : .secondary)
                .scaleEffect(isDragging ? 1.06 : 1, anchor: .top)

                center()
                    .opacity(isDragging ? 0 : 1)
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.25), value: isDragging)
        .accessibilityElement()
        .accessibilityLabel(Text("Playback Position"))
        .accessibilityValue(Text("\(shownTime.minutesSeconds) of \(duration.minutesSeconds)"))
        .accessibilityAdjustableAction { direction in
            let step: TimeInterval = 10
            switch direction {
            case .increment: onSeek(min(elapsed + step, duration))
            case .decrement: onSeek(max(elapsed - step, 0))
            @unknown default: break
            }
        }
    }
}

extension PlaybackScrubber where Center == EmptyView {
    init(elapsed: TimeInterval, duration: TimeInterval, onSeek: @escaping (TimeInterval) -> Void) {
        self.init(elapsed: elapsed, duration: duration, center: { EmptyView() }, onSeek: onSeek)
    }
}
