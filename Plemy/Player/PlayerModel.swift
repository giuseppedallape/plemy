import AVFoundation
import MediaPlayer
import PlexKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Playback queue on top of `AVQueuePlayer`.
///
/// Only the current and the next track are loaded into the player, so the next
/// one is buffered ahead (near-gapless) without loading the whole queue.
/// True gapless and crossfade will need an `AVAudioEngine` back end later.
@Observable
final class PlayerModel {
    private(set) var queue: [PlexMetadata] = []
    private(set) var currentIndex: Int?
    private(set) var isPlaying = false
    private(set) var elapsed: TimeInterval = 0

    var current: PlexMetadata? {
        guard let currentIndex, queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var duration: TimeInterval { current?.durationSeconds ?? 0 }
    var hasNext: Bool {
        guard let currentIndex else { return false }
        return currentIndex + 1 < queue.count
    }

    /// Exposed for AirPlay route pickers.
    @ObservationIgnored let avPlayer = AVQueuePlayer()

    @ObservationIgnored private var server: PlexServerClient?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var lastTimelineReport = Date.distantPast
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var artwork: (trackID: String, value: MPMediaItemArtwork)?

    init() {
        avPlayer.actionAtItemEnd = .advance
        observePlayer()
        Self.registerRemoteCommands(for: self)
    }

    func attach(to server: PlexServerClient) {
        if self.server?.baseURL != server.baseURL { stop() }
        self.server = server
    }

    // MARK: Controls

    func play(_ tracks: [PlexMetadata], startingAt index: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        if shuffled {
            queue = tracks.shuffled()
            load(index: 0)
        } else {
            queue = tracks
            load(index: min(max(index, 0), tracks.count - 1))
        }
        resume()
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard let currentIndex else { return }
        if avPlayer.items().isEmpty { load(index: currentIndex) }
        activateAudioSession()
        avPlayer.play()
        isPlaying = true
        updateNowPlaying()
        report(.playing)
    }

    func pause() {
        avPlayer.pause()
        isPlaying = false
        updateNowPlaying()
        report(.paused)
    }

    func next() {
        guard let currentIndex, currentIndex + 1 < queue.count else { return }
        report(.stopped)
        load(index: currentIndex + 1)
    }

    func previous() {
        guard let currentIndex else { return }
        if elapsed > 3 || currentIndex == 0 {
            seek(to: 0)
        } else {
            report(.stopped)
            load(index: currentIndex - 1)
        }
    }

    func seek(to time: TimeInterval) {
        avPlayer.seek(to: CMTime(seconds: time, preferredTimescale: 600))
        elapsed = time
        updateNowPlaying()
    }

    func stop() {
        if current != nil { report(.stopped) }
        avPlayer.pause()
        avPlayer.removeAllItems()
        queue = []
        currentIndex = nil
        isPlaying = false
        elapsed = 0
        updateNowPlaying()
    }

    // MARK: Queue loading

    private func load(index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        elapsed = 0
        avPlayer.removeAllItems()
        for track in queue[index..<min(index + 2, queue.count)] {
            if let item = makeItem(for: track) { avPlayer.insert(item, after: nil) }
        }
        if isPlaying { avPlayer.play() }
        updateNowPlaying()
        loadArtwork()
        if isPlaying { report(.playing) }
    }

    private func makeItem(for track: PlexMetadata) -> AVPlayerItem? {
        guard let url = server?.directStreamURL(for: track) else { return nil }
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 30
        return item
    }

    private func itemDidFinish() {
        guard let currentIndex else { return }
        if let finished = current { report(.stopped, track: finished, position: duration) }

        guard currentIndex + 1 < queue.count else {
            isPlaying = false
            elapsed = 0
            updateNowPlaying()
            return
        }
        // AVQueuePlayer already moved to the buffered next item; top up the one after.
        self.currentIndex = currentIndex + 1
        elapsed = 0
        if currentIndex + 2 < queue.count, let item = makeItem(for: queue[currentIndex + 2]) {
            avPlayer.insert(item, after: nil)
        }
        updateNowPlaying()
        loadArtwork()
        report(.playing)
    }

    // MARK: Observation

    private func observePlayer() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.itemDidFinish() }
        }
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite, current != nil else { return }
        elapsed = seconds
        if isPlaying, Date.now.timeIntervalSince(lastTimelineReport) > 10 {
            report(.playing)
        }
    }

    private func activateAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
        #endif
    }

    // MARK: Plex timeline

    private func report(_ state: PlexServerClient.PlaybackState, track: PlexMetadata? = nil, position: TimeInterval? = nil) {
        guard let server, let track = track ?? current else { return }
        lastTimelineReport = .now
        let position = position ?? elapsed
        Task { try? await server.reportTimeline(track: track, state: state, position: position) }
    }

    // MARK: Now Playing (Control Center, Lock Screen, menu bar)

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let track = current else {
            center.nowPlayingInfo = nil
            #if os(macOS)
            center.playbackState = .stopped
            #endif
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artist = track.artistName { info[MPMediaItemPropertyArtist] = artist }
        if let album = track.parentTitle { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork, artwork.trackID == track.id { info[MPMediaItemPropertyArtwork] = artwork.value }
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = isPlaying ? .playing : .paused
        #endif
    }

    private func loadArtwork() {
        artworkTask?.cancel()
        guard let track = current,
              let url = server?.imageURL(for: track.artworkPath, size: 1000) else { return }
        artworkTask = Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let value = Self.makeArtwork(from: data),
                  !Task.isCancelled, current?.id == track.id else { return }
            artwork = (track.id, value)
            updateNowPlaying()
        }
    }

    /// Nonisolated: MediaPlayer calls the artwork handler on a background queue.
    nonisolated private static func makeArtwork(from data: Data) -> MPMediaItemArtwork? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        #else
        guard let image = NSImage(data: data) else { return nil }
        #endif
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Nonisolated: MediaPlayer calls command handlers outside the main actor.
    nonisolated private static func registerRemoteCommands(for model: PlayerModel) {
        let center = MPRemoteCommandCenter.shared()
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
