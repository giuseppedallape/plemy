import SwiftUI
import PlexKit

/// "Up Next" inside Now Playing: shuffle/repeat toggles, then the upcoming tracks.
/// Long-press and drag to reorder, swipe to remove, tap to play.
struct QueuePanel: View {
    @Environment(PlayerModel.self) private var player

    var body: some View {
        let upNext = player.upNext
        VStack(alignment: .leading, spacing: 10) {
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

    private func header(isEmpty: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                Text("Up Next")
                    .font(.title3.bold())
                Spacer()
                HStack(spacing: 10) {
                    QueueToggle(isOn: player.isShuffled, systemImage: "shuffle") {
                        withAnimation(.snappy) { player.toggleShuffle() }
                    }
                    .accessibilityLabel(Text("Shuffle"))
                    .accessibilityValue(player.isShuffled ? Text("On") : Text("Off"))

                    QueueToggle(isOn: player.repeatMode != .off, systemImage: player.repeatMode.systemImage) {
                        player.cycleRepeatMode()
                    }
                    .accessibilityLabel(Text(player.repeatMode.label))
                }
            }
            if !isEmpty {
                HStack {
                    let upNext = player.upNext
                    let minutes = Int(upNext.compactMap(\.track.durationSeconds).reduce(0, +) / 60)
                    Text("\(upNext.count) songs, \(minutes) minutes")
                    Spacer()
                    Button("Clear") {
                        withAnimation { player.clearUpNext() }
                    }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// Rounded square toggle, filled when on (Apple Music's shuffle/repeat buttons).
private struct QueueToggle: View {
    let isOn: Bool
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 40, height: 32)
                .foregroundStyle(isOn ? AnyShapeStyle(.black) : AnyShapeStyle(.primary))
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isOn ? AnyShapeStyle(.primary.opacity(0.85)) : AnyShapeStyle(.primary.opacity(0.12)))
                }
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
