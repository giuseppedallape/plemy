import SwiftUI
import PlexKit

/// Each tab's navigation: one path that every page is pushed onto, so pages always stack
/// in the order they were opened (mixing value links with item destinations doesn't).
struct PlexStack<Root: View>: View {
    @State private var path = NavigationPath()
    /// Shared by the covers (sources) and the pages that zoom out of them. Set on the
    /// stack itself so pushed pages see it too, not only the root.
    @Namespace private var zoomNamespace
    @ViewBuilder let root: () -> Root

    var body: some View {
        NavigationStack(path: $path) {
            root()
                .plexDestinations()
        }
        .environment(\.zoomNamespace, zoomNamespace)
        .environment(\.openPage, OpenPage { path.append($0) })
    }
}

/// Pushes a page from code (a button that can't be a NavigationLink).
struct OpenPage {
    fileprivate let push: (any Hashable) -> Void

    func callAsFunction(_ value: some Hashable) {
        push(value)
    }
}

extension EnvironmentValues {
    @Entry var openPage = OpenPage { _ in }
}

/// An artist page opened from one of their albums: that cover stands in when Plex has
/// no photo of the artist.
struct ArtistPage: Hashable {
    let artist: PlexMetadata
    let fallbackArtwork: String?
}

extension View {
    /// A tab's title, large and on the same row as its toolbar buttons (iOS 26 style),
    /// instead of a large title under an empty bar.
    func tabTitle(_ title: LocalizedStringKey) -> some View {
        navigationTitle(title)
            #if os(iOS)
            .toolbarTitleDisplayMode(.inlineLarge)
            #endif
    }
}
