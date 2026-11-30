import SwiftUI
import PlexKit

/// iOS 26 zoom navigation: a page grows out of the cover that was tapped, and shrinks
/// back into it on the way back, like Apple Music.
///
/// Each tab's stack (`PlexStack`) provides a namespace; covers mark themselves as sources
/// (`zoomSource`) and the destination pages zoom from the one with the same ID.
extension EnvironmentValues {
    @Entry var zoomNamespace: Namespace.ID?
    /// Set by `PlexLink` for the artwork inside its label (`zoomSourceHere()`).
    @Entry var zoomSourceID: String?
}

/// A page to open, and the exact artwork it zooms out of.
struct PlexPage: Hashable {
    let item: PlexMetadata
    let zoomID: String
}

/// A link to an item's page that grows out of the artwork marked `zoomSourceHere()` in
/// its label. `context` tells apart the same item shown twice on a screen (a featured
/// card and a shelf): with a shared ID the system wouldn't know where to zoom from.
struct PlexLink<Label: View>: View {
    let item: PlexMetadata
    let context: String
    @ViewBuilder let label: () -> Label

    var body: some View {
        let id = "\(context)/\(item.ratingKey)"
        NavigationLink(value: PlexPage(item: item, zoomID: id)) {
            label().environment(\.zoomSourceID, id)
        }
    }
}

extension View {
    func zoomSource(_ id: String) -> some View {
        modifier(ZoomSource(id: id))
    }

    /// Marks this view as where the enclosing `PlexLink`'s page zooms out of.
    func zoomSourceHere() -> some View {
        modifier(ZoomSourceHere())
    }

    func zoomDestination(_ id: String?) -> some View {
        modifier(ZoomDestination(id: id))
    }
}

private struct ZoomSource: ViewModifier {
    @Environment(\.zoomNamespace) private var namespace
    let id: String

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

private struct ZoomSourceHere: ViewModifier {
    @Environment(\.zoomSourceID) private var id

    func body(content: Content) -> some View {
        if let id {
            content.zoomSource(id)
        } else {
            content
        }
    }
}

private struct ZoomDestination: ViewModifier {
    @Environment(\.zoomNamespace) private var namespace
    let id: String?

    func body(content: Content) -> some View {
        #if os(iOS)
        if let namespace, let id {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
        #else
        content
        #endif
    }
}
