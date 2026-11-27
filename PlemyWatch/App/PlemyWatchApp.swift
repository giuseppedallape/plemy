import SwiftUI
import PlexKit

@main
struct PlemyWatchApp: App {
    @State private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(model)
                .environment(model.player)
                .environment(model.downloads)
                .environment(model.settings)
                .task { await model.start() }
        }
        // Relaunched in the background to finish downloads; the manager reconnects to its
        // session as soon as the model is created.
        .backgroundTask(.urlSession("dev.plemy.watch.downloads")) { }
    }
}
