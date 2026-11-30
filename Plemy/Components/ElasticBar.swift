import SwiftUI

/// Apple Music's thin bar that swells while held (progress and volume).
///
/// Dragging is relative: touching never jumps, the value moves by how far the finger
/// travels, so small corrections are easy. The parent owns `dragValue` so it can show
/// the value being dragged (e.g. the time under the finger) before committing it.
struct ElasticBar: View {
    /// Current value, 0…1, shown while idle.
    let value: Double
    /// 0…1 while dragging, `nil` when idle.
    @Binding var dragValue: Double?
    /// Called on every movement (volume applies live).
    var onChange: (Double) -> Void = { _ in }
    /// Called once on release (progress seeks here).
    var onCommit: (Double) -> Void = { _ in }

    @State private var dragStart: Double?

    private var isDragging: Bool { dragValue != nil }
    private var shown: Double { min(max(dragValue ?? value, 0), 1) }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            // The filled part is clipped by the track, so at zero there's nothing (no dot).
            Capsule()
                .fill(.primary.opacity(0.22))
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(.primary.opacity(isDragging ? 1 : 0.7))
                        .frame(width: width * shown)
                }
                .clipShape(.capsule)
            .frame(height: isDragging ? 14 : 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(drag(width: width))
        }
        .frame(height: 30)
        .padding(.horizontal, isDragging ? -6 : 0)
        .animation(.spring(duration: 0.3, bounce: 0.25), value: isDragging)
        .sensoryFeedback(.selection, trigger: isDragging) { _, dragging in dragging }
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                let start = dragStart ?? value
                if dragStart == nil { dragStart = start }
                let delta = width > 0 ? gesture.translation.width / width : 0
                let new = min(max(start + delta, 0), 1)
                dragValue = new
                onChange(new)
            }
            .onEnded { _ in
                if let dragValue { onCommit(dragValue) }
                dragValue = nil
                dragStart = nil
            }
    }
}
