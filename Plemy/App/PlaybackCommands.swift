import SwiftUI

/// "Controls" menu with Apple Music's keyboard shortcuts (Mac menu bar, iPad hardware keyboard).
struct PlaybackCommands: Commands {
    let player: PlayerModel

    var body: some Commands {
        CommandMenu("Controls") {
            Button(player.isPlaying ? "Pause" : "Play") { player.togglePlayPause() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(player.current == nil)

            Divider()

            Button("Next") { player.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(!player.hasNext)

            Button("Previous") { player.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(player.current == nil)

            Divider()

            Toggle("Shuffle", isOn: Binding(
                get: { player.isShuffled },
                set: { _ in player.toggleShuffle() }
            ))

            Picker("Repeat", selection: Binding(
                get: { player.repeatMode },
                set: { player.repeatMode = $0 }
            )) {
                Text("Off").tag(RepeatMode.off)
                Text("All").tag(RepeatMode.all)
                Text("One").tag(RepeatMode.one)
            }
        }
    }
}
