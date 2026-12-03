import SwiftUI
import PlexKit

enum AppTab: Hashable {
    case home, library, search
}

/// The Apple Music–style shell: tabs on iPhone, sidebar on iPad and Mac, mini player always at hand.
struct MainTabView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @Environment(AppSettings.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.scenePhase) private var scenePhase

    @State private var selection: AppTab = .home

    var body: some View {
        TabView(selection: $selection) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                PlexStack { HomeView() }
            }
            Tab("Library", systemImage: "square.stack.fill", value: AppTab.library) {
                PlexStack { LibraryView() }
            }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                PlexStack { SearchView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .playerChrome()
        .task {
            downloads.attach(to: library.server)
            player.attach(to: library.server)
            player.sourceResolver = { [downloads, settings, network, server = library.server] track in
                // Downloaded beats streaming; otherwise the quality for the current network.
                if let local = downloads.localFile(for: track) {
                    return .init(open: server.audioSource(for: track, quality: local.quality, localFile: local.url), quality: local.quality)
                }
                let quality = network.isExpensive ? settings.cellularQuality : settings.wifiQuality
                return .init(open: server.audioSource(for: track, quality: quality, localFile: nil), quality: quality)
            }
            player.options = { [settings] in (settings.normalizesVolume, settings.crossfade) }
            await player.restoreQueue(for: library.server.machineIdentifier)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { player.saveNow() }
        }
        .onDisappear { player.stop() }
    }
}

extension View {
    /// Mini player, Now Playing and queue confirmations around a tab shell.
    func playerChrome() -> some View {
        modifier(PlayerChrome())
    }
}

private struct PlayerChrome: ViewModifier {
    @Environment(PlayerModel.self) private var player
    @State private var showsNowPlaying = false
    /// The player zooms out of the mini player and back into it.
    @Namespace private var playerZoom

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory {
                MiniPlayerView { showsNowPlaying = true }
                    .matchedTransitionSource(id: "nowPlaying", in: playerZoom)
            }
            .fullScreenCover(isPresented: $showsNowPlaying) {
                NowPlayingView(palette: PaletteCache.shared.immediate(player.current?.artworkPath))
                    .navigationTransition(.zoom(sourceID: "nowPlaying", in: playerZoom))
            }
            #else
            .safeAreaInset(edge: .bottom) {
                MiniPlayerView { showsNowPlaying = true }
                    .frame(height: 56)
                    .glassEffect(.regular, in: .capsule)
                    .frame(maxWidth: 560)
                    .padding(.bottom, 12)
            }
            .sheet(isPresented: $showsNowPlaying) {
                NowPlayingView()
                    .frame(minWidth: 460, minHeight: 680)
            }
            #endif
            .overlay { noticeHUD }
    }

    /// Brief confirmation after Play Next / Add to Queue, then fades away.
    private var noticeHUD: some View {
        ZStack {
            if let notice = player.notice {
                QueueNoticeHUD(notice: notice)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                    .id(notice.id)
                    .task {
                        try? await Task.sleep(for: .seconds(1.4))
                        player.dismissNotice(notice.id)
                    }
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.25), value: player.notice)
        .sensoryFeedback(.success, trigger: player.notice?.id) { _, new in new != nil }
        .allowsHitTesting(false)
    }
}
