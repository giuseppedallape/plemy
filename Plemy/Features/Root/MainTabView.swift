import SwiftUI

enum AppTab: Hashable {
    case home, library, search
}

/// The Apple Music–style shell: tabs on iPhone, sidebar on iPad and Mac, mini player always at hand.
struct MainTabView: View {
    @Environment(Library.self) private var library
    @Environment(PlayerModel.self) private var player

    @State private var selection: AppTab = .home
    @State private var showsNowPlaying = false

    var body: some View {
        TabView(selection: $selection) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                NavigationStack { HomeView() }
            }
            Tab("Library", systemImage: "square.stack.fill", value: AppTab.library) {
                NavigationStack { LibraryView() }
            }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                NavigationStack { SearchView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        #if os(iOS)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView { showsNowPlaying = true }
        }
        .fullScreenCover(isPresented: $showsNowPlaying) {
            NowPlayingView()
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
        .task { player.attach(to: library.server) }
    }
}
