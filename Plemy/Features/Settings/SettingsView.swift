import SwiftUI
import PlexKit

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(DownloadManager.self) private var downloads
    @Environment(WatchLink.self) private var watchLink
    @Environment(PlayerModel.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var confirmsRemoveAll = false

    var body: some View {
        @Bindable var settings = settings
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
                Picker(selection: $settings.wifiQuality) {
                    qualityOptions
                } label: {
                    Label("Wi-Fi", systemImage: "wifi")
                }
                Picker(selection: $settings.cellularQuality) {
                    qualityOptions
                } label: {
                    Label("Cellular", systemImage: "antenna.radiowaves.left.and.right")
                }
            } header: {
                Text("Streaming Quality")
            } footer: {
                Text("Original plays your files untouched, lossless when they are. Lower qualities are converted by your Plex server and use less data.")
            }

            Section {
                @Bindable var player = player
                Toggle(isOn: $player.isCrossfadeOn) {
                    Label("Crossfade", systemImage: "circle.lefthalf.filled")
                }
                if player.isCrossfadeOn {
                    LabeledContent {
                        Stepper(value: $player.crossfadeLength, in: 1...12, step: 1) {
                            Text("\(Int(player.crossfadeLength)) s")
                                .monospacedDigit()
                        }
                        .fixedSize()
                    } label: {
                        Label("Length", systemImage: "timer")
                    }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text("Songs always follow each other without gaps. Crossfade blends songs from different albums; consecutive songs of the same album stay gapless, as recorded.")
            }

            Section {
                Picker(selection: $settings.downloadQuality) {
                    qualityOptions
                } label: {
                    Label("Quality", systemImage: "arrow.down.circle")
                }
                Toggle(isOn: $settings.downloadOverCellular) {
                    Label("Download over Cellular", systemImage: "antenna.radiowaves.left.and.right")
                }
                LabeledContent {
                    Text(downloads.totalBytes, format: .byteCount(style: .file))
                } label: {
                    Label("Storage Used", systemImage: "internaldrive")
                }
                if !downloads.completed.isEmpty || !downloads.pending.isEmpty {
                    Button("Remove All Downloads", role: .destructive) {
                        confirmsRemoveAll = true
                    }
                }
            } header: {
                Text("Downloads")
            } footer: {
                Text("A lossless album can take more than 1 GB. Changing the quality applies to new downloads.")
            }

            if watchLink.isAvailable {
                Section {
                    LabeledContent("Songs on Watch", value: "\(watchLink.downloaded.count)")
                    if !watchLink.pending.isEmpty {
                        LabeledContent("Downloading", value: "\(watchLink.pending.count)")
                    }
                    LabeledContent("Storage on Watch") {
                        Text(watchLink.bytes, format: .byteCount(style: .file))
                    }
                } header: {
                    Text("Apple Watch")
                } footer: {
                    Text("Download quality is set in Plemy on the Watch (320 kbps by default).")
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
        .confirmationDialog("Remove All Downloads", isPresented: $confirmsRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("Downloaded music will only play when you're connected to your server.")
        }
    }

    private var qualityOptions: some View {
        ForEach(PlaybackQuality.allCases) { quality in
            Text(quality.title).tag(quality)
        }
    }

    private static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }
}
