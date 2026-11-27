import SwiftUI

/// Apple Music–style progress bar: a thin track that swells while held.
///
/// Dragging is relative (touching never jumps): the position moves by how far the
/// finger travels, so small corrections are easy. Seeks once on release.
struct PlaybackScrubber<Center: View>: View {
    let elapsed: TimeInterval
    let duration: TimeInterval
    /// Shown between the time labels (the audio quality badge).
    @ViewBuilder var center: () -> Center
    let onSeek: (TimeInterval) -> Void

    /// Progress (0…1) while dragging; `nil` when idle.
    @State private var dragProgress: Double?
    @State private var dragStart: Double?

    private var isDragging: Bool { dragProgress != nil }

    private var playbackProgress: Double {
        guard duration > 0 else { return 0 }
        return min(max(elapsed / duration, 0), 1)
    }

    private var shownProgress: Double { dragProgress ?? playbackProgress }
    private var shownTime: TimeInterval { shownProgress * duration }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.primary.opacity(0.22))
                    Capsule()
                        .fill(.primary.opacity(isDragging ? 1 : 0.7))
                        .frame(width: max(width * shownProgress, isDragging ? 12 : 7))
                }
                .frame(height: isDragging ? 14 : 7)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(drag(width: width))
            }
            .frame(height: 30)
            .padding(.horizontal, isDragging ? -6 : 0)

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
        .sensoryFeedback(.selection, trigger: isDragging) { _, dragging in dragging }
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

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = dragStart ?? playbackProgress
                if dragStart == nil { dragStart = start }
                let delta = width > 0 ? value.translation.width / width : 0
                dragProgress = min(max(start + delta, 0), 1)
            }
            .onEnded { _ in
                if let dragProgress { onSeek(dragProgress * duration) }
                dragProgress = nil
                dragStart = nil
            }
    }
}

extension PlaybackScrubber where Center == EmptyView {
    init(elapsed: TimeInterval, duration: TimeInterval, onSeek: @escaping (TimeInterval) -> Void) {
        self.init(elapsed: elapsed, duration: duration, center: { EmptyView() }, onSeek: onSeek)
    }
}
