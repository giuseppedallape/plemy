import SwiftUI
import PlexKit
import WatchKit

/// Everything the Watch app knows: account, server, settings, downloads and player.
///
/// The account comes from the iPhone over WatchConnectivity; when the iPhone app isn't
/// around, the user can link the Watch with a 4-character code at plex.tv/link.
@Observable
final class WatchModel {
    enum Phase: Equatable {
        case launching
        case needsAccount
        case linking(code: String)
        case connecting
        case ready
        /// Server unreachable, downloaded music still playable.
        case offline
        case failed(String)
    }

    private(set) var phase: Phase = .launching
    private(set) var server: PlexServerClient?
    private(set) var section: PlexLibrarySection?

    let settings: WatchSettings
    let downloads: PlexDownloadManager
    let player: WatchPlayer

    @ObservationIgnored let bridge = WatchBridge()
    @ObservationIgnored let clientInfo = PlexClientInfo.watch()
    @ObservationIgnored private lazy var plexTV = PlexTVClient(client: clientInfo)
    @ObservationIgnored private let keychain = KeychainStore(service: "dev.plemy.Plemy.watch")
    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?

    private enum Keys {
        static let token = "plex.accountToken"
        static let serverID = "plex.selectedServer"
        static let queuedDownloads = "watch.queuedDownloads"
        static let queuedRemovals = "watch.queuedRemovals"
        static let connection = "plex.lastConnection"
    }

    /// The last connection that worked, so the next launch opens the library at once.
    private struct SavedConnection: Codable {
        let name: String
        let machineIdentifier: String
        let url: URL
        let token: String
        let section: PlexLibrarySection
    }

    init() {
        let settings = WatchSettings()
        self.settings = settings
        downloads = PlexDownloadManager(
            sessionIdentifier: "dev.plemy.watch.downloads",
            quality: { settings.downloadQuality }
        )
        player = WatchPlayer()

        player.urlResolver = { [downloads, settings, weak self] track in
            if let local = downloads.localURL(for: track) { return local }
            let quality = settings.streamingQuality
            // The original stays the file here: the watch has no seeking to make exact.
            if quality.bitrate == nil { return self?.server?.directStreamURL(for: track) }
            return self?.server?.streamURL(for: track, quality: quality)
        }
        bridge.onCredentials = { [weak self] token, serverID in self?.receive(token: token, serverID: serverID) }
        bridge.onDownloadRequest = { [weak self] keys in self?.requestDownloads(keys) }
        bridge.onRemoveRequest = { [weak self] keys in self?.requestRemovals(keys) }
        trackDownloadsForStatus()
    }

    // MARK: Lifecycle

    func start() async {
        guard phase == .launching else { return }
        bridge.activate()
        if let token = keychain.string(for: Keys.token) {
            if let saved = savedConnection() {
                // Open straight away on the last connection; check it in the background.
                use(PlexServerClient(name: saved.name, machineIdentifier: saved.machineIdentifier,
                                     baseURL: saved.url, token: saved.token, client: clientInfo),
                    section: saved.section)
                await verifySavedConnection(token: token)
            } else {
                await connect(token: token)
            }
        } else {
            phase = DownloadFiles.hasCompletedDownloads ? .offline : .needsAccount
        }
    }

    func retry() async {
        if let token = keychain.string(for: Keys.token) {
            await connect(token: token)
        } else {
            phase = .needsAccount
        }
    }

    // MARK: Account

    /// From the iPhone. An empty token means the iPhone signed out.
    private func receive(token: String?, serverID: String?) {
        if let serverID, !serverID.isEmpty {
            UserDefaults.standard.set(serverID, forKey: Keys.serverID)
        }
        guard let token, !token.isEmpty else {
            if keychain.string(for: Keys.token) != nil { signOut() }
            return
        }
        let changed = token != keychain.string(for: Keys.token)
        guard changed || phase != .ready else { return }
        keychain.set(token, for: Keys.token)
        linkTask?.cancel()
        Task { await connect(token: token) }
    }

    /// Fallback without the iPhone: a short code to enter at plex.tv/link.
    func startLinking() {
        linkTask?.cancel()
        linkTask = Task {
            do {
                let pin = try await plexTV.createPin(strong: false)
                phase = .linking(code: pin.code)
                let token = try await plexTV.waitForToken(pin: pin)
                keychain.set(token, for: Keys.token)
                await connect(token: token)
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelLinking() {
        linkTask?.cancel()
        phase = .needsAccount
    }

    func signOut() {
        linkTask?.cancel()
        player.stop()
        keychain.set(nil, for: Keys.token)
        keychain.set(nil, for: Keys.connection)
        ListCache.removeAll()
        ArtworkCache.shared.removeAll()
        server = nil
        section = nil
        phase = .needsAccount
    }

    // MARK: Server

    /// Finds the server from plex.tv and the fastest working address (~2 s).
    /// `quietly` keeps the library on screen while it runs (refreshing a saved connection).
    private func connect(token: String, quietly: Bool = false) async {
        if !quietly { phase = .connecting }
        do {
            let servers = try await plexTV.servers(token: token)
            let savedID = UserDefaults.standard.string(forKey: Keys.serverID)
            guard let resource = servers.first(where: { $0.clientIdentifier == savedID }) ?? servers.first else {
                phase = .failed(String(localized: "This Plex account has no servers you can access."))
                return
            }
            let connection = try await PlexConnectionResolver.resolve(resource, client: clientInfo)
            let server = try PlexServerClient(resource: resource, connection: connection, accountToken: token, client: clientInfo)
            guard let section = try await server.musicSections().first else {
                phase = .failed(String(localized: "\(resource.name) has no music library."))
                return
            }
            use(server, section: section)
            if let url = connection.url {
                save(SavedConnection(name: resource.name, machineIdentifier: resource.clientIdentifier, url: url,
                                     token: resource.accessToken ?? token, section: section))
            }
        } catch PlexError.unauthorized {
            signOut()
        } catch {
            phase = DownloadFiles.hasCompletedDownloads ? .offline : .failed(error.localizedDescription)
        }
    }

    private func use(_ server: PlexServerClient, section: PlexLibrarySection) {
        self.server = server
        self.section = section
        downloads.attach(to: server)
        player.server = server
        phase = .ready
        processQueuedRequests()
    }

    /// A quick request to the saved address. If it doesn't answer (away from home, the
    /// server moved), look the server up again without leaving the library.
    private func verifySavedConnection(token: String) async {
        guard let server else { return }
        let reachable = await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await server.musicSections()) != nil }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        guard !reachable else { return }
        await connect(token: token, quietly: true)
    }

    private func savedConnection() -> SavedConnection? {
        guard let json = keychain.string(for: Keys.connection) else { return nil }
        return try? JSONDecoder().decode(SavedConnection.self, from: Data(json.utf8))
    }

    private func save(_ connection: SavedConnection) {
        guard let data = try? JSONEncoder().encode(connection) else { return }
        keychain.set(String(decoding: data, as: UTF8.self), for: Keys.connection)
    }

    // MARK: Library lists

    /// A list from the server, through the Watch's cache: yields the saved copy at once,
    /// then the server's when the copy is missing or older than `maxAge`.
    func list(
        _ key: String,
        maxAge: TimeInterval,
        fetch: @escaping (PlexServerClient) async throws -> [PlexMetadata]
    ) -> AsyncStream<[PlexMetadata]> {
        let scope = server?.machineIdentifier ?? UserDefaults.standard.string(forKey: Keys.serverID) ?? "none"
        let server = server
        return AsyncStream { continuation in
            let task = Task {
                let saved = await ListCache.load(key, server: scope)
                if let saved { continuation.yield(saved.items) }
                if let server, saved.map({ $0.age > maxAge }) ?? true,
                   let fresh = try? await fetch(server) {
                    if fresh != saved?.items { continuation.yield(fresh) }
                    await ListCache.save(fresh, key: key, server: scope)
                } else if saved == nil {
                    continuation.yield([])
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The latest copy of a list (for Play / Shuffle without showing it).
    func items(_ key: String, maxAge: TimeInterval, fetch: @escaping (PlexServerClient) async throws -> [PlexMetadata]) async -> [PlexMetadata] {
        var latest: [PlexMetadata] = []
        for await items in list(key, maxAge: maxAge, fetch: fetch) { latest = items }
        return latest
    }

    // MARK: Downloads requested from the iPhone

    private func requestDownloads(_ keys: [String]) {
        guard let server else {
            queue(keys, under: Keys.queuedDownloads)
            return
        }
        Task {
            guard let tracks = try? await server.metadata(ratingKeys: keys) else {
                queue(keys, under: Keys.queuedDownloads)
                return
            }
            downloads.download(tracks)
        }
    }

    private func requestRemovals(_ keys: [String]) {
        let tracks = keys.compactMap { downloads.completed[$0]?.track ?? downloads.pending[$0]?.track }
        downloads.remove(tracks)
    }

    private func queue(_ keys: [String], under key: String) {
        let existing = UserDefaults.standard.stringArray(forKey: key) ?? []
        UserDefaults.standard.set(existing + keys, forKey: key)
    }

    private func processQueuedRequests() {
        let defaults = UserDefaults.standard
        if let keys = defaults.stringArray(forKey: Keys.queuedDownloads), !keys.isEmpty {
            defaults.removeObject(forKey: Keys.queuedDownloads)
            requestDownloads(keys)
        }
        if let keys = defaults.stringArray(forKey: Keys.queuedRemovals), !keys.isEmpty {
            defaults.removeObject(forKey: Keys.queuedRemovals)
            requestRemovals(keys)
        }
    }

    // MARK: Status for the iPhone

    /// Tells the iPhone what's on the Watch whenever downloads change (coalesced).
    private func trackDownloadsForStatus() {
        withObservationTracking {
            _ = downloads.completed.count
            _ = downloads.pending.count
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.scheduleStatus()
                self?.trackDownloadsForStatus()
            }
        }
    }

    private func scheduleStatus() {
        statusTask?.cancel()
        statusTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            sendStatus()
        }
    }

    func sendStatus() {
        let completed = downloads.completed
        bridge.sendStatus(
            downloaded: Array(completed.keys),
            albums: Array(Set(completed.values.compactMap(\.track.parentRatingKey))),
            pending: Array(downloads.pending.keys),
            bytes: downloads.totalBytes
        )
    }
}

extension PlexClientInfo {
    /// This Watch, as Plex should see it (its own device, separate from the iPhone).
    static func watch(defaults: UserDefaults = .standard) -> PlexClientInfo {
        let key = "plex.clientIdentifier"
        let identifier = defaults.string(forKey: key) ?? {
            let new = UUID().uuidString
            defaults.set(new, forKey: key)
            return new
        }()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return PlexClientInfo(
            identifier: identifier,
            product: "Plemy",
            version: version,
            platform: "watchOS",
            platformVersion: "\(os.majorVersion).\(os.minorVersion)",
            device: "Apple Watch",
            deviceName: WKInterfaceDevice.current().name
        )
    }
}
