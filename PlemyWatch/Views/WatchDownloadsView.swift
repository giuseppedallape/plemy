import SwiftUI
import PlexKit

struct WatchDownloadsView: View {
    @Environment(PlexDownloadManager.self) private var downloads

    var body: some View {
        let albums = downloads.albums
        List {
            if !downloads.pending.isEmpty {
                Section {
                    Label {
                        Text("\(downloads.pending.count) downloading")
                    } icon: {
                        ProgressView().controlSize(.mini)
                    }
                }
            }
            ForEach(albums) { album in
                NavigationLink {
                    WatchTrackListView(title: album.title, subtitle: album.artist, artworkPath: album.artworkPath) {
                        album.tracks
                    }
                } label: {
                    HStack(spacing: 10) {
                        WatchArtwork(path: album.artworkPath, size: 36)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(album.title).lineLimit(2)
                            if let artist = album.artist {
                                Text(artist)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        downloads.remove(album.tracks)
                    } label: {
                        Label("Remove Download", systemImage: "trash")
                    }
                }
            }
        }
        .overlay {
            if albums.isEmpty && downloads.pending.isEmpty {
                ContentUnavailableView(
                    "No Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Use Download to Apple Watch on your iPhone, or the download button here.")
                )
            }
        }
        .navigationTitle("Downloaded")
    }
}

struct WatchSettingsView: View {
    @Environment(WatchModel.self) private var model
    @Environment(WatchSettings.self) private var settings
    @Environment(PlexDownloadManager.self) private var downloads

    @State private var confirmsRemoveAll = false

    var body: some View {
        @Bindable var settings = settings
        List {
            Section("Downloads") {
                Picker("Quality", selection: $settings.downloadQuality) {
                    ForEach(PlaybackQuality.allCases) { Text($0.watchTitle).tag($0) }
                }
                LabeledContent("Storage Used") {
                    Text(downloads.totalBytes, format: .byteCount(style: .file))
                }
                if !downloads.completed.isEmpty {
                    Button("Remove All Downloads", role: .destructive) { confirmsRemoveAll = true }
                }
            }
            Section {
                Picker("Quality", selection: $settings.streamingQuality) {
                    ForEach(PlaybackQuality.allCases) { Text($0.watchTitle).tag($0) }
                }
            } header: {
                Text("Streaming")
            } footer: {
                Text("Original keeps lossless files: big on a Watch and heavy on the battery.")
            }
            Section("Server") {
                LabeledContent("Name", value: model.server?.name ?? "—")
                Button("Sign Out", role: .destructive) { model.signOut() }
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Remove All Downloads", isPresented: $confirmsRemoveAll) {
            Button("Remove All Downloads", role: .destructive) { downloads.removeAll() }
        }
    }
}
