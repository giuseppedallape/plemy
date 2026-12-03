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
/// Published to `MPNowPlayingInfoCenter` at every change of track, play state or
/// position; the system runs the clock in between from the playback rate.
extension PlayerModel {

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

    func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let track = current else {
            center.nowPlayingInfo = nil
            #if os(macOS)
            center.playbackState = .stopped
            #endif
            return
        }
        let running = isPlaying && !isBuffering
        var info = Self.metadata(for: track, artwork: artworkCache[track.artworkPath ?? ""])
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = running ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = isPlaying ? .playing : .paused
        #endif
    }

    func loadArtwork() {
        artworkTask?.cancel()
        guard let track = current else { return }
        artworkTask = Task {
            guard await artwork(for: track) != nil, !Task.isCancelled else { return }
            updateNowPlaying()
        }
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
