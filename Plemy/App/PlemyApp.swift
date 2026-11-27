import SwiftUI

@main
struct PlemyApp: App {
    @State private var app = AppModel()
    @State private var player = PlayerModel()
    @State private var settings: AppSettings
    @State private var network = NetworkMonitor()
    @State private var downloads: DownloadManager

    init() {
        let settings = AppSettings()
        _settings = State(initialValue: settings)
        _downloads = State(initialValue: DownloadManager(settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(player)
                .environment(settings)
                .environment(network)
                .environment(downloads)
                .task { await app.start() }
        }
        .commands { PlaybackCommands(player: player) }
        #if os(iOS)
        // Relaunched in the background to finish downloads: the manager reconnects to the
        // session when it's created, which happens before this runs.
        .backgroundTask(.urlSession(DownloadManager.sessionIdentifier)) { }
        #endif
        #if os(macOS)
        .defaultSize(width: 1100, height: 760)
        #endif
    }
}
