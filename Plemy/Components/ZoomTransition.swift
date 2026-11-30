import SwiftUI

/// iOS 26 zoom navigation: a page grows out of the cover that was tapped, and shrinks
/// back into it on the way back, like Apple Music.
///
/// Each tab's stack gets a namespace (`zoomRoot()`); covers mark themselves as sources
/// (`zoomSource`) and the destination pages zoom from the one with the same ID.
extension EnvironmentValues {
    @Entry var zoomNamespace: Namespace.ID?
}

extension View {
    /// Inside a NavigationStack: gives its pages a zoom namespace.
    func zoomRoot() -> some View {
        modifier(ZoomRoot())
    }

    func zoomSource(_ id: String) -> some View {
        modifier(ZoomSource(id: id))
    }

    func zoomDestination(_ id: String) -> some View {
        modifier(ZoomDestination(id: id))
    }
}

private struct ZoomRoot: ViewModifier {
    @Namespace private var namespace

    func body(content: Content) -> some View {
        content.environment(\.zoomNamespace, namespace)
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

private struct ZoomDestination: ViewModifier {
    @Environment(\.zoomNamespace) private var namespace
    let id: String

    func body(content: Content) -> some View {
        #if os(iOS)
        if let namespace {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
        #else
        content
        #endif
    }
}
