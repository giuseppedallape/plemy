import SwiftUI
import PlexKit

extension Library {
    /// Every track an item stands for: itself, an album's tracks, an artist's or playlist's.
    func tracks(for item: PlexMetadata) async throws -> [PlexMetadata] {
        switch item.kind {
        case .track: [item]
        case .album: try await server.children(of: item.ratingKey)
        case .artist: try await server.allTracks(of: item.ratingKey)
        case .playlist: try await server.playlistItems(item.ratingKey)
        case nil: []
        }
    }
}

/// Play / Shuffle / Play Next / Add to Queue for any track, album, artist or playlist.
/// Used in context menus and "…" menus.
struct PlaybackMenu: View {
    @Environment(Library.self) private var library: Library?
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @Environment(WatchLink.self) private var watchLink

    let item: PlexMetadata

    var body: some View {
        if item.kind != .track {
            Button("Play", systemImage: "play") {
                perform { player.play($0) }
            }
            Button("Shuffle", systemImage: "shuffle") {
                perform { player.play($0, shuffled: true) }
            }
            Divider()
        }
        Button("Play Next", systemImage: "text.insert") {
            perform { player.playNext($0) }
        }
        Button("Add to Queue", systemImage: "text.append") {
            perform { player.addToQueue($0) }
        }
        Divider()
        if downloads.state(of: item) == nil || item.kind != .track {
            Button("Download", systemImage: "arrow.down.circle") {
                perform { downloads.download($0) }
            }
            .disabled(library == nil)
        }
        if downloads.hasDownloads(for: item) {
            Button("Remove Download", systemImage: "trash", role: .destructive) {
                perform { downloads.remove($0) }
            }
        }
        if watchLink.isAvailable {
            Divider()
            Button("Download to Apple Watch", systemImage: "applewatch") {
                perform { tracks in
                    watchLink.download(tracks.map(\.ratingKey))
                    player.showNotice(.sentToWatch)
                }
            }
            .disabled(library == nil)
            if watchLink.hasDownloads(for: item) {
                Button("Remove from Apple Watch", systemImage: "applewatch.slash", role: .destructive) {
                    perform { watchLink.remove($0.map(\.ratingKey)) }
                }
            }
        }
    }

    private func perform(_ action: @escaping ([PlexMetadata]) -> Void) {
        let library = library
        let item = item
        Task {
            let tracks: [PlexMetadata]
            if let library {
                tracks = (try? await library.tracks(for: item)) ?? []
            } else {
                tracks = item.kind == .track ? [item] : []
            }
            guard !tracks.isEmpty else { return }
            action(tracks)
        }
    }
}

extension View {
    /// Long-press menu with the playback actions for `item`.
    func playbackContextMenu(for item: PlexMetadata) -> some View {
        contextMenu { PlaybackMenu(item: item) }
    }
}

/// Apple Music–style confirmation HUD ("Playing Next", "Added to Queue").
struct QueueNoticeHUD: View {
    let notice: QueueNotice

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: notice.systemImage)
                .font(.system(size: 34, weight: .medium))
                .symbolEffect(.bounce, value: notice.id)
            Text(notice.title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
        }
        .frame(width: 150, height: 130)
        .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// "…" toolbar button with the playback actions for `item` (album, playlist, artist pages).
    func playbackToolbarMenu(for item: PlexMetadata) -> some View {
        toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    PlaybackMenu(item: item)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
    }
}
