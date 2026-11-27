import SwiftUI
import PlexKit
import WatchKit

struct WatchHomeView: View {
    @Environment(WatchModel.self) private var model
    @Environment(WatchPlayer.self) private var player

    var body: some View {
        NavigationStack {
            List {
                if let track = player.current {
                    NavigationLink {
                        NowPlayingView()
                    } label: {
                        HStack(spacing: 10) {
                            WatchArtwork(path: track.artworkPath, size: 36)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(track.title)
                                    .lineLimit(1)
                                if let artist = track.artistName {
                                    Text(artist)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }

                Section {
                    NavigationLink {
                        WatchDownloadsView()
                    } label: {
                        Label("Downloaded", systemImage: "arrow.down.circle")
                    }
                    if model.phase == .ready {
                        NavigationLink {
                            WatchAlbumsView()
                        } label: {
                            Label("Albums", systemImage: "square.stack")
                        }
                        NavigationLink {
                            WatchPlaylistsView()
                        } label: {
                            Label("Playlists", systemImage: "music.note.list")
                        }
                    }
                } footer: {
                    if model.phase == .offline {
                        Text("Offline: showing downloaded music")
                    }
                }

                Section {
                    NavigationLink {
                        WatchSettingsView()
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .navigationTitle("Plemy")
        }
    }
}

/// Square cover: the copy saved with downloads, or the server's photo transcoder.
struct WatchArtwork: View {
    @Environment(WatchModel.self) private var model
    let path: String?
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let file = DownloadFiles.existingArtworkFile(for: path),
               let image = UIImage(contentsOfFile: file.path()) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let url = model.server?.imageURL(for: path, size: Int(size * 2)) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    placeholder
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: max(size / 8, 3)))
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(.gray.opacity(0.3))
            Image(systemName: "music.note")
                .font(.system(size: size / 3))
                .foregroundStyle(.secondary)
        }
    }
}
