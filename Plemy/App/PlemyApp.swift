import SwiftUI

@main
struct PlemyApp: App {
    @State private var app = AppModel()
    @State private var player = PlayerModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(player)
                .task { await app.start() }
        }
        .commands { PlaybackCommands(player: player) }
        #if os(macOS)
        .defaultSize(width: 1100, height: 760)
        #endif
    }
}
