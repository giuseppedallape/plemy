import Foundation
import PlexKit

/// The iPhone side of the iPhone ↔ Watch link.
///
/// Sends the Plex account to the Watch (so it never signs in on its own), forwards
/// "Download to Apple Watch" requests, and keeps what the Watch reports it has.
@Observable
final class WatchLink {
    /// A Watch is paired and has Plemy installed.
    private(set) var isAvailable = false
    private(set) var downloaded: Set<String> = []
    private(set) var downloadedAlbums: Set<String> = []
    private(set) var pending: Set<String> = []
    private(set) var bytes: Int64 = 0

    func hasDownloads(for item: PlexMetadata) -> Bool {
        switch item.kind {
        case .track: downloaded.contains(item.ratingKey) || pending.contains(item.ratingKey)
        case .album: downloadedAlbums.contains(item.ratingKey)
        default: false
        }
    }

    #if os(iOS)
    @ObservationIgnored private var delegate: PhoneSessionDelegate?
    /// Last account sent; re-sent once the session activates.
    @ObservationIgnored private var credentials: [String: String] = [:]

    func activate() {
        guard WCSession.isSupported() else { return }
        let delegate = PhoneSessionDelegate { @Sendable [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        self.delegate = delegate
        WCSession.default.delegate = delegate
        WCSession.default.activate()
    }

    /// `nil` token tells the Watch the iPhone signed out.
    func sendCredentials(token: String?, serverID: String?) {
        credentials = [WatchSync.token: token ?? "", WatchSync.serverID: serverID ?? ""]
        pushCredentials()
    }

    func download(_ keys: [String]) {
        guard isAvailable, !keys.isEmpty else { return }
        WCSession.default.transferUserInfo([WatchSync.download: keys])
        pending.formUnion(keys)
    }

    func remove(_ keys: [String]) {
        guard isAvailable, !keys.isEmpty else { return }
        WCSession.default.transferUserInfo([WatchSync.remove: keys])
        downloaded.subtract(keys)
        pending.subtract(keys)
    }

    private func pushCredentials() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              !credentials.isEmpty else { return }
        try? session.updateApplicationContext(credentials)
    }

    private func handle(_ event: PhoneSessionDelegate.Event) {
        switch event {
        case let .state(available):
            isAvailable = available
            pushCredentials()
        case let .status(status):
            downloaded = Set(status.downloaded)
            downloadedAlbums = Set(status.albums)
            pending = Set(status.pending)
            bytes = status.bytes
        }
    }
    #else
    // No Watch on the Mac.
    func activate() {}
    func sendCredentials(token: String?, serverID: String?) {}
    func download(_ keys: [String]) {}
    func remove(_ keys: [String]) {}
    #endif
}

#if os(iOS)
import WatchConnectivity

/// WatchConnectivity calls back on its own queue: unpack here, pass Sendable values on.
nonisolated final class PhoneSessionDelegate: NSObject, WCSessionDelegate, Sendable {
    struct Status: Sendable {
        let downloaded: [String]
        let albums: [String]
        let pending: [String]
        let bytes: Int64
    }

    enum Event: Sendable {
        case state(available: Bool)
        case status(Status)
    }

    private let onEvent: @Sendable (Event) -> Void

    init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        report(session)
        deliver(session.receivedApplicationContext)
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        report(session)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        deliver(applicationContext)
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // Switched to another Watch: start talking to the new one.
        session.activate()
    }

    private func report(_ session: WCSession) {
        onEvent(.state(available: session.activationState == .activated && session.isPaired && session.isWatchAppInstalled))
    }

    private func deliver(_ context: [String: Any]) {
        guard let downloaded = context[WatchSync.downloaded] as? [String] else { return }
        onEvent(.status(Status(
            downloaded: downloaded,
            albums: context[WatchSync.downloadedAlbums] as? [String] ?? [],
            pending: context[WatchSync.pending] as? [String] ?? [],
            bytes: (context[WatchSync.bytes] as? NSNumber)?.int64Value ?? 0
        )))
    }
}
#endif
