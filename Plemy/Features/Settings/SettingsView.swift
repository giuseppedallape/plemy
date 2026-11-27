import SwiftUI
import PlexKit

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section("Account") {
                LabeledContent("Signed In As", value: app.user?.displayName ?? "—")
            }

            if let library = app.library {
                Section("Server") {
                    LabeledContent("Name", value: library.server.name)
                    LabeledContent("Library", value: library.section.title)
                    LabeledContent("Connection") { Text(library.connectionKind) }
                    Button("Change Server") {
                        dismiss()
                        app.chooseAnotherServer()
                    }
                }
            }

            Section {
                Button("Sign Out", role: .destructive) {
                    dismiss()
                    app.signOut()
                }
            }

            Section {
                LabeledContent("Version", value: Self.version)
            } footer: {
                Text("Plemy is not affiliated with Plex Inc.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(role: .close) { dismiss() }
            }
        }
    }

    private static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }
}
