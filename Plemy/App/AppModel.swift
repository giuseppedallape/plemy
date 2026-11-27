import SwiftUI
import PlexKit

/// Sign-in, server choice and connection. Owns the app's top-level phase.
@Observable
final class AppModel {
    enum Phase {
        case launching
        case signedOut
        case awaitingApproval(URL)
        case choosingServer([PlexResource])
        case connecting(serverName: String?)
        case ready(Library)
        case failed(String)
        /// The server can't be reached but there is downloaded music to play.
        case offline
    }

    private(set) var phase: Phase = .launching
    private(set) var user: PlexUser?

    var library: Library? {
        if case .ready(let library) = phase { library } else { nil }
    }

    @ObservationIgnored let clientInfo = PlexClientInfo.current()
    @ObservationIgnored private lazy var plexTV = PlexTVClient(client: clientInfo)
    @ObservationIgnored private let keychain = KeychainStore(service: "dev.plemy.Plemy")
    @ObservationIgnored private var accountToken: String?
    @ObservationIgnored private var servers: [PlexResource] = []
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    /// Receives the account whenever it's ready or gone, for the Apple Watch.
    @ObservationIgnored var watchLink: WatchLink?
    @ObservationIgnored private let webAuth = WebAuthSession()

    private enum Keys {
        static let accountToken = "plex.accountToken"
        static let selectedServer = "plex.selectedServer"
    }

    // MARK: Launch

    func start() async {
        guard case .launching = phase else { return }
        guard let token = keychain.string(for: Keys.accountToken) else {
            phase = .signedOut
            return
        }
        accountToken = token
        await loadServers()
    }

    func retry() async {
        if accountToken == nil { phase = .signedOut } else { await loadServers() }
    }

    // MARK: Sign-in

    func signIn() {
        signInTask?.cancel()
        signInTask = Task {
            do {
                let pin = try await plexTV.createPin()
                // No forwardUrl: plex.tv ignores custom schemes and lands on watch.plex.tv instead.
                let url = plexTV.authURL(for: pin)
                phase = .awaitingApproval(url)
                webAuth.start(url: url)
                let token = try await plexTV.waitForToken(pin: pin)
                webAuth.cancel()
                keychain.set(token, for: Keys.accountToken)
                accountToken = token
                await loadServers()
            } catch {
                webAuth.cancel()
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Shows the plex.tv page again if the user closed the sheet before approving.
    func reopenSignInPage() {
        if case .awaitingApproval(let url) = phase { webAuth.start(url: url) }
    }

    func cancelSignIn() {
        webAuth.cancel()
        signInTask?.cancel()
        signInTask = nil
        phase = .signedOut
    }

    func signOut() {
        signInTask?.cancel()
        keychain.set(nil, for: Keys.accountToken)
        UserDefaults.standard.removeObject(forKey: Keys.selectedServer)
        QueueStore.clear()
        watchLink?.sendCredentials(token: nil, serverID: nil)
        accountToken = nil
        user = nil
        servers = []
        phase = .signedOut
    }

    // MARK: Servers

    private func loadServers() async {
        guard let token = accountToken else {
            phase = .signedOut
            return
        }
        phase = .connecting(serverName: nil)
        do {
            async let account = plexTV.user(token: token)
            servers = try await plexTV.servers(token: token)
            user = try? await account

            let savedID = UserDefaults.standard.string(forKey: Keys.selectedServer)
            if let saved = servers.first(where: { $0.clientIdentifier == savedID }) {
                await connect(to: saved)
            } else if servers.count == 1 {
                await connect(to: servers[0])
            } else {
                phase = .choosingServer(servers)
            }
        } catch PlexError.unauthorized {
            signOut()
        } catch {
            failOrGoOffline(error)
        }
    }

    func chooseAnotherServer() {
        phase = .choosingServer(servers)
    }

    func connect(to resource: PlexResource) async {
        guard let token = accountToken else { return }
        phase = .connecting(serverName: resource.name)
        do {
            let connection = try await PlexConnectionResolver.resolve(resource, client: clientInfo)
            let server = try PlexServerClient(resource: resource, connection: connection, accountToken: token, client: clientInfo)
            guard let section = try await server.musicSections().first else {
                phase = .failed(String(localized: "\(resource.name) has no music library."))
                return
            }
            UserDefaults.standard.set(resource.clientIdentifier, forKey: Keys.selectedServer)
            phase = .ready(Library(server: server, section: section, connection: connection))
            watchLink?.sendCredentials(token: token, serverID: resource.clientIdentifier)
        } catch {
            failOrGoOffline(error)
        }
    }

    // MARK: Offline

    /// No network or server: with downloads, open them instead of an error screen.
    private func failOrGoOffline(_ error: any Error) {
        if Self.isConnectivityError(error), DownloadFiles.hasCompletedDownloads {
            phase = .offline
        } else {
            phase = .failed(error.localizedDescription)
        }
    }

    private static func isConnectivityError(_ error: any Error) -> Bool {
        if case PlexError.noReachableConnection = error { return true }
        guard let urlError = error as? URLError else { return false }
        return [.notConnectedToInternet, .timedOut, .cannotFindHost, .cannotConnectToHost,
                .networkConnectionLost, .dnsLookupFailed, .dataNotAllowed].contains(urlError.code)
    }
}
