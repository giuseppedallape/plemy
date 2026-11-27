import SwiftUI
import PlexKit

/// Lives in the tab bar accessory on iPhone/iPad (like Apple Music) and in a glass bar on Mac.
struct MiniPlayerView: View {
    @Environment(PlayerModel.self) private var player
    #if os(iOS)
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    #endif

    let expand: () -> Void

    private var isCompact: Bool {
        #if os(iOS)
        placement == .inline
        #else
        false
        #endif
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let track = player.current {
                    ArtworkView(path: track.artworkPath, size: 40, cornerRadius: 6)
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.fill.tertiary)
                        .overlay { Image(systemName: "music.note").foregroundStyle(.tertiary) }
                }
            }
            .frame(width: isCompact ? 28 : 36, height: isCompact ? 28 : 36)

            VStack(alignment: .leading, spacing: 0) {
                Text(player.current?.title ?? String(localized: "Not Playing"))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if !isCompact, let artist = player.current?.artistName {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.title3)
                    .frame(width: 32, height: 32)
            }
            .disabled(player.current == nil)
            .accessibilityLabel(player.isPlaying ? Text("Pause") : Text("Play"))

            if !isCompact {
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 32, height: 32)
                }
                .disabled(!player.hasNext)
                .accessibilityLabel(Text("Next"))
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .contentShape(.rect)
        .onTapGesture {
            if player.current != nil { expand() }
        }
    }
}
