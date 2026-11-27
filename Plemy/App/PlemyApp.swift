import SwiftUI
import PlexKit

@main
struct PlemyApp: App {
    @State private var app = AppModel()
    @State private var player = PlayerModel()
    @State private var settings: AppSettings
    @State private var network = NetworkMonitor()
    @State private var downloads: DownloadManager
    @State private var watchLink = WatchLink()

    init() {
        let settings = AppSettings()
        _settings = State(initialValue: settings)
        _downloads = State(initialValue: DownloadManager(
            sessionIdentifier: DownloadManager.appSessionIdentifier,
            quality: { settings.downloadQuality },
            allowsCellular: { settings.downloadOverCellular }
        ))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(player)
                .environment(settings)
                .environment(network)
                .environment(downloads)
                .environment(watchLink)
                .task {
                    app.watchLink = watchLink
                    watchLink.activate()
                    await app.start()
                }
        }
        .commands { PlaybackCommands(player: player) }
        #if os(iOS)
        // Relaunched in the background to finish downloads: the manager reconnects to the
        // session when it's created, which happens before this runs.
        .backgroundTask(.urlSession(DownloadManager.appSessionIdentifier)) { }
        #endif
        #if os(macOS)
        .defaultSize(width: 1100, height: 760)
        #endif
    }
}
