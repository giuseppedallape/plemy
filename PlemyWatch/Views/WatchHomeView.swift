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
                            WatchArtistsView()
                        } label: {
                            Label("Artists", systemImage: "music.mic")
                        }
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

/// A cover (or round artist photo) from the Watch's artwork cache.
struct WatchArtwork: View {
    @Environment(WatchModel.self) private var model
    let path: String?
    var size: CGFloat = 40
    var isCircle = false

    @State private var image: UIImage?

    init(path: String?, size: CGFloat = 40, isCircle: Bool = false) {
        self.path = path
        self.size = size
        self.isCircle = isCircle
        // Already in memory: show it on the first frame, no flash while scrolling.
        _image = State(initialValue: ArtworkCache.shared.cached(path, pixels: ArtworkCache.pixels(for: size)))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(.gray.opacity(0.3))
                Image(systemName: isCircle ? "music.mic" : "music.note")
                    .font(.system(size: size / 3))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(isCircle ? AnyShape(.circle) : AnyShape(.rect(cornerRadius: max(size / 8, 3))))
        .task(id: path) {
            let pixels = ArtworkCache.pixels(for: size)
            if let cached = ArtworkCache.shared.cached(path, pixels: pixels) {
                image = cached
                return
            }
            image = nil
            guard let path else { return }
            image = await ArtworkCache.shared.image(for: path, pixels: pixels, server: model.server)
        }
    }
}
