import SwiftUI
import PlexKit

/// "Up Next" inside Now Playing: shuffle/repeat capsules, then the upcoming tracks.
/// Long-press and drag to reorder, swipe to remove, tap to play. Scrolling the list
/// sets `isExpanded`, and the player hands it the whole screen.
struct QueuePanel: View {
    @Environment(PlayerModel.self) private var player
    @Binding var isExpanded: Bool

    var body: some View {
        let upNext = player.upNext
        VStack(alignment: .leading, spacing: 14) {
            toggles
            header(isEmpty: upNext.isEmpty)

            List {
                ForEach(upNext) { entry in
                    Button { player.jump(to: entry.id) } label: {
                        QueueRow(track: entry.track)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowSeparatorTint(.primary.opacity(0.12))
                }
                .onMove { player.moveUpNext(fromOffsets: $0, toOffset: $1) }
                .onDelete { player.removeUpNext(atOffsets: $0) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            // Bounces even when the queue fits, so a pull down can bring the controls back.
            .scrollBounceBehavior(.always, axes: .vertical)
            // Scrolling up expands the queue, scrolling back to the top brings the controls
            // back. While expanded, room at the end keeps even a short queue scrollable
            // (otherwise it would fit, jump to the top and collapse at once).
            .contentMargins(.bottom, isExpanded ? 360 : 0, for: .scrollContent)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                if !isExpanded, offset > 20 {
                    isExpanded = true
                } else if isExpanded, offset <= 0 {
                    isExpanded = false
                }
            }
            .overlay {
                if upNext.isEmpty {
                    Text(player.repeatMode == .off ? "Nothing Up Next" : "The queue will repeat")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.03),
                    .init(color: .black, location: 0.95),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    /// Wide capsules, like Apple Music's row above the queue.
    private var toggles: some View {
        HStack(spacing: 12) {
            QueueToggle(isOn: player.isShuffled, systemImage: "shuffle") {
                withAnimation(.snappy) { player.toggleShuffle() }
            }
            .accessibilityLabel(Text("Shuffle"))
            .accessibilityValue(player.isShuffled ? Text("On") : Text("Off"))

            QueueToggle(isOn: player.repeatMode != .off, systemImage: player.repeatMode.systemImage) {
                player.cycleRepeatMode()
            }
            .accessibilityLabel(Text(player.repeatMode.label))

            QueueToggle(isOn: player.isCrossfadeOn, systemImage: "circle.lefthalf.filled") {
                withAnimation(.snappy) { player.isCrossfadeOn.toggle() }
            }
            .accessibilityLabel(Text("Crossfade"))
            .accessibilityValue(player.isCrossfadeOn ? Text("On") : Text("Off"))
        }
    }

    private func header(isEmpty: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Up Next")
                    .font(.title3.bold())
                if !isEmpty {
                    let upNext = player.upNext
                    let minutes = Int(upNext.compactMap(\.track.durationSeconds).reduce(0, +) / 60)
                    Text("\(upNext.count) songs, \(minutes) minutes")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !isEmpty {
                Button("Clear") {
                    withAnimation { player.clearUpNext() }
                }
                .buttonStyle(.plain)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// Capsule toggle, filled when on (Apple Music's shuffle/repeat buttons).
private struct QueueToggle: View {
    let isOn: Bool
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(isOn ? AnyShapeStyle(.black.opacity(0.75)) : AnyShapeStyle(.primary))
                .background {
                    Capsule()
                        .fill(isOn ? AnyShapeStyle(.primary.opacity(0.8)) : AnyShapeStyle(.primary.opacity(0.14)))
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: isOn)
        .animation(.snappy, value: isOn)
    }
}

private struct QueueRow: View {
    let track: PlexMetadata

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(path: track.artworkPath, size: 44, cornerRadius: 5)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .lineLimit(1)
                if let artist = track.artistName {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
    }
}
