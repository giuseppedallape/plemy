import SwiftUI
import PlexKit

struct ServerPickerView: View {
    @Environment(AppModel.self) private var app
    let servers: [PlexResource]

    var body: some View {
        List(servers) { server in
            Button {
                Task { await app.connect(to: server) }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "server.rack")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name)
                            .font(.headline)
                        Text([server.platform, server.productVersion].compactMap(\.self).joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if server.presence == false {
                        Text("Offline")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .overlay {
            if servers.isEmpty {
                ContentUnavailableView(
                    "No Servers Found",
                    systemImage: "server.rack",
                    description: Text("This Plex account has no servers you can access.")
                )
            }
        }
        .navigationTitle("Choose a Server")
        .toolbar {
            ToolbarItem {
                Button("Sign Out", role: .destructive) { app.signOut() }
            }
        }
    }
}
