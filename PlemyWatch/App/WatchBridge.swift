import Foundation
import PlexKit
import WatchConnectivity

/// The Watch side of the iPhone ↔ Watch link.
///
/// Receives the account and download requests from the iPhone, and reports back what is
/// downloaded on the Watch so the iPhone can show it.
final class WatchBridge {
    var onCredentials: ((String?, String?) -> Void)?
    var onDownloadRequest: (([String]) -> Void)?
    var onRemoveRequest: (([String]) -> Void)?

    private var delegate: WatchSessionDelegate?

    func activate() {
        guard WCSession.isSupported() else { return }
        let delegate = WatchSessionDelegate { @Sendable [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        self.delegate = delegate
        WCSession.default.delegate = delegate
        WCSession.default.activate()
    }

    func sendStatus(downloaded: [String], albums: [String], pending: [String], bytes: Int64) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        try? session.updateApplicationContext([
            WatchSync.downloaded: downloaded,
            WatchSync.downloadedAlbums: albums,
            WatchSync.pending: pending,
            WatchSync.bytes: bytes,
        ])
    }

    private func handle(_ event: WatchSessionDelegate.Event) {
        switch event {
        case let .credentials(token, serverID): onCredentials?(token, serverID)
        case let .download(keys): onDownloadRequest?(keys)
        case let .remove(keys): onRemoveRequest?(keys)
        }
    }
}

/// WatchConnectivity calls back on its own queue: unpack the dictionaries here,
/// pass only Sendable values on.
nonisolated final class WatchSessionDelegate: NSObject, WCSessionDelegate, Sendable {
    enum Event: Sendable {
        case credentials(token: String?, serverID: String?)
        case download([String])
        case remove([String])
    }

    private let onEvent: @Sendable (Event) -> Void

    init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        guard activationState == .activated else { return }
        deliver(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        deliver(applicationContext)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if let keys = userInfo[WatchSync.download] as? [String], !keys.isEmpty {
            onEvent(.download(keys))
        }
        if let keys = userInfo[WatchSync.remove] as? [String], !keys.isEmpty {
            onEvent(.remove(keys))
        }
    }

    private func deliver(_ context: [String: Any]) {
        guard context.keys.contains(WatchSync.token) else { return }
        onEvent(.credentials(
            token: context[WatchSync.token] as? String,
            serverID: context[WatchSync.serverID] as? String
        ))
    }
}
