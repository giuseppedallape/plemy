import SwiftUI
import PlexKit

/// Shown when the server can't be reached but music is downloaded:
/// the Downloaded screen with the full player, and a way to try again.
struct OfflineRootView: View {
    @Environment(AppModel.self) private var app
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @Environment(AppSettings.self) private var settings

    var body: some View {
        TabView {
            Tab("Downloaded", systemImage: "arrow.down.circle") {
                NavigationStack {
                    DownloadedView()
                        .safeAreaInset(edge: .top) { offlineBanner }
                }
            }
        }
        .playerChrome()
        .task {
            // Only downloaded files can play without a server.
            player.options = { [settings] in (false, settings.crossfade) }
            player.sourceResolver = { [downloads] track in
                downloads.localFile(for: track).map { .init(open: AudioSources.file($0.url), quality: $0.quality) }
            }
        }
    }

    private var offlineBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.slash")
            Text("Offline: showing downloaded music")
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Retry") {
                Task { await app.retry() }
            }
            .fontWeight(.semibold)
        }
        .font(.footnote)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal)
    }
}
