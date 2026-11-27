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

    func signIn(openURL: OpenURLAction) {
        signInTask?.cancel()
        signInTask = Task {
            do {
                let pin = try await plexTV.createPin()
                let url = plexTV.authURL(for: pin, forwardURL: URL(string: "plemy://auth"))
                phase = .awaitingApproval(url)
                openURL(url)
                let token = try await plexTV.waitForToken(pin: pin)
                keychain.set(token, for: Keys.accountToken)
                accountToken = token
                await loadServers()
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        phase = .signedOut
    }

    func signOut() {
        signInTask?.cancel()
        keychain.set(nil, for: Keys.accountToken)
        UserDefaults.standard.removeObject(forKey: Keys.selectedServer)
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
            phase = .failed(error.localizedDescription)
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
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}
