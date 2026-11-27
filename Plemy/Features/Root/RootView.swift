import SwiftUI
import PlexKit

/// Switches between onboarding, connection states and the main app.
struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            switch app.phase {
            case .launching:
                ProgressView()
            case .signedOut, .awaitingApproval:
                SignInView()
            case .choosingServer(let servers):
                NavigationStack { ServerPickerView(servers: servers) }
            case .connecting(let name):
                VStack(spacing: 12) {
                    ProgressView()
                    if let name {
                        Text("Connecting to \(name)…")
                    } else {
                        Text("Connecting…")
                    }
                }
                .foregroundStyle(.secondary)
            case .ready(let library):
                MainTabView()
                    .environment(library)
                    .id(library.server.machineIdentifier)
            case .offline:
                OfflineRootView()
            case .failed(let message):
                ContentUnavailableView {
                    Label("Something Went Wrong", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry") { Task { await app.retry() } }
                        .buttonStyle(.glassProminent)
                    Button("Sign Out", role: .destructive) { app.signOut() }
                }
            }
        }
        .animation(.default, value: phaseID)
    }

    private var phaseID: Int {
        switch app.phase {
        case .launching: 0
        case .signedOut: 1
        case .awaitingApproval: 2
        case .choosingServer: 3
        case .connecting: 4
        case .ready: 5
        case .failed: 6
        case .offline: 7
        }
    }
}
