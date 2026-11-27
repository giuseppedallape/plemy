import AuthenticationServices
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Shows the plex.tv approval page in an in-app browser sheet.
///
/// plex.tv doesn't redirect back to the app reliably, so the sheet isn't how we learn the
/// result: `AppModel` polls the PIN and calls `cancel()` to close the sheet once approved.
final class WebAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func start(url: URL) {
        cancel()
        // `@Sendable`: the completion may run off the main actor; nothing to do there anyway.
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("plemy")) { @Sendable _, _ in }
        session.presentationContextProvider = self
        // Share Safari's cookies, so an existing plex.tv login is reused.
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        session.start()
    }

    func cancel() {
        session?.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let key = scenes.flatMap(\.windows).first(where: \.isKeyWindow) { return key }
        return ASPresentationAnchor(windowScene: scenes.first!)
        #else
        return NSApp.keyWindow ?? NSApp.windows.first ?? NSWindow()
        #endif
    }
}
