import AVFoundation
import MediaPlayer
import PlexKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Lock Screen, Dynamic Island, Control Center, menu bar and remote commands.
///
/// - iOS: an `MPNowPlayingSession` bound to the player publishes playback state itself;
///   each `AVPlayerItem` carries its own metadata. Publishing state by hand to
///   `MPNowPlayingInfoCenter` leaves iOS thinking the app is paused.
/// - macOS: `MPNowPlayingInfoCenter` with an explicit `playbackState`.
extension PlayerModel {

    func attachNowPlayingMetadata(to item: AVPlayerItem, track: PlexMetadata) {
        #if os(iOS)
        item.nowPlayingInfo = Self.metadata(for: track, artwork: artworkCache[track.artworkPath ?? ""])
        if item.nowPlayingInfo?[MPMediaItemPropertyArtwork] == nil {
            Task {
                guard let artwork = await artwork(for: track) else { return }
                item.nowPlayingInfo?[MPMediaItemPropertyArtwork] = artwork
            }
        }
        #endif
    }

    nonisolated static func metadata(for track: PlexMetadata, artwork: MPMediaItemArtwork?) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let duration = track.durationSeconds { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artist = track.artistName { info[MPMediaItemPropertyArtist] = artist }
        if let album = track.parentTitle { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        return info
    }

    /// macOS only: iOS publishes through `nowPlayingSession` automatically.
    func updateNowPlaying() {
        #if os(macOS)
        let center = MPNowPlayingInfoCenter.default()
        guard let track = current else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info = Self.metadata(for: track, artwork: artworkCache[track.artworkPath ?? ""])
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        #endif
    }

    func loadArtwork() {
        #if os(macOS)
        artworkTask?.cancel()
        guard let track = current else { return }
        artworkTask = Task {
            guard await artwork(for: track) != nil, !Task.isCancelled else { return }
            updateNowPlaying()
        }
        #endif
    }

    func artwork(for track: PlexMetadata) async -> MPMediaItemArtwork? {
        guard let path = track.artworkPath else { return nil }
        if let cached = artworkCache[path] { return cached }
        var image: PlatformImage?
        if let url = server?.imageURL(for: path, size: 1000) {
            image = await ImageCache.shared.image(for: url)
        }
        // Offline: the cover saved with the download.
        if image == nil, let file = DownloadFiles.existingArtworkFile(for: path) {
            image = await ImageCache.shared.image(contentsOf: file)
        }
        guard let image else { return nil }
        let artwork = Self.makeArtwork(from: image)
        if artworkCache.count > 50 { artworkCache.removeAll() }
        artworkCache[path] = artwork
        return artwork
    }

    /// Nonisolated: MediaPlayer calls the artwork handler on a background queue.
    nonisolated private static func makeArtwork(from image: PlatformImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Nonisolated: MediaPlayer calls command handlers outside the main actor.
    nonisolated static func registerRemoteCommands(on center: MPRemoteCommandCenter, for model: PlayerModel) {
        center.playCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak model] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in model?.seek(to: position) }
            return .success
        }
    }
}
