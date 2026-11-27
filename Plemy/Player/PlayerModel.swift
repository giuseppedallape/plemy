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
///
/// Now Playing (Lock Screen, Dynamic Island, Control Center):
/// - iOS: an `MPNowPlayingSession` bound to the player publishes playback state itself;
///   each `AVPlayerItem` carries its own metadata. Publishing state by hand to
///   `MPNowPlayingInfoCenter` leaves iOS thinking the app is paused.
/// - macOS: `MPNowPlayingInfoCenter` with an explicit `playbackState`.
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
    /// Keyed by Plex artwork path, so a whole album downloads its cover once.
    @ObservationIgnored private var artworkCache: [String: MPMediaItemArtwork] = [:]
    #if os(iOS)
    @ObservationIgnored private let nowPlayingSession: MPNowPlayingSession
    #endif

    init() {
        avPlayer.actionAtItemEnd = .advance
        #if os(iOS)
        nowPlayingSession = MPNowPlayingSession(players: [avPlayer])
        nowPlayingSession.automaticallyPublishesNowPlayingInfo = true
        Self.registerRemoteCommands(on: nowPlayingSession.remoteCommandCenter, for: self)
        #else
        Self.registerRemoteCommands(on: .shared(), for: self)
        #endif
        observePlayer()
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
        #if os(iOS)
        nowPlayingSession.becomeActiveIfPossible()
        #endif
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

    /// Moves to the already-buffered next item instead of rebuilding the queue,
    /// so playback and the system Now Playing widgets switch without a gap.
    func next() {
        guard let currentIndex, currentIndex + 1 < queue.count else { return }
        report(.stopped)
        if bufferedIndices.contains(currentIndex + 1) {
            avPlayer.advanceToNextItem()
            didMove(to: currentIndex + 1)
        } else {
            load(index: currentIndex + 1)
        }
    }

    func previous() {
        guard let currentIndex else { return }
        if elapsed > 3 || currentIndex == 0 {
            seek(to: 0)
            return
        }
        report(.stopped)
        // [current, next] → [current, previous, current′, next] → advance → [previous, current′, next]
        guard let playing = avPlayer.currentItem, let previous = makeItem(at: currentIndex - 1) else {
            load(index: currentIndex - 1)
            return
        }
        avPlayer.insert(previous, after: playing)
        if let again = makeItem(at: currentIndex) {
            avPlayer.insert(again, after: previous)
        }
        avPlayer.advanceToNextItem()
        didMove(to: currentIndex - 1)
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
        itemIndices = [:]
        queue = []
        currentIndex = nil
        isPlaying = false
        elapsed = 0
        updateNowPlaying()
    }

    // MARK: Queue loading

    /// Which queue index each item in the player stands for.
    @ObservationIgnored private var itemIndices: [ObjectIdentifier: Int] = [:]

    private var bufferedIndices: Set<Int> {
        Set(avPlayer.items().compactMap { itemIndices[ObjectIdentifier($0)] })
    }

    /// Starts a fresh queue at `index`. Only used for a new queue or as a fallback:
    /// clearing the player briefly empties the system Now Playing widgets.
    private func load(index: Int) {
        guard queue.indices.contains(index) else { return }
        avPlayer.removeAllItems()
        itemIndices = [:]
        if let item = makeItem(at: index) { avPlayer.insert(item, after: nil) }
        if isPlaying { avPlayer.play() }
        didMove(to: index)
    }

    private func didMove(to index: Int) {
        currentIndex = index
        elapsed = 0
        topUpBuffer()
        updateNowPlaying()
        loadArtwork()
        if isPlaying { report(.playing) }
    }

    /// Keeps the track after the current one loaded in the player, so it starts instantly.
    private func topUpBuffer() {
        let live = Set(avPlayer.items().map(ObjectIdentifier.init))
        itemIndices = itemIndices.filter { live.contains($0.key) }
        guard let currentIndex, currentIndex + 1 < queue.count,
              !bufferedIndices.contains(currentIndex + 1),
              let item = makeItem(at: currentIndex + 1) else { return }
        avPlayer.insert(item, after: nil)
    }

    private func makeItem(at index: Int) -> AVPlayerItem? {
        guard queue.indices.contains(index) else { return nil }
        let track = queue[index]
        guard let url = server?.directStreamURL(for: track) else { return nil }
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 30
        itemIndices[ObjectIdentifier(item)] = index
        #if os(iOS)
        item.nowPlayingInfo = Self.metadata(for: track, artwork: artworkCache[track.artworkPath ?? ""])
        if item.nowPlayingInfo?[MPMediaItemPropertyArtwork] == nil {
            Task {
                guard let artwork = await artwork(for: track) else { return }
                item.nowPlayingInfo?[MPMediaItemPropertyArtwork] = artwork
            }
        }
        #endif
        return item
    }

    private func itemDidFinish(_ finished: ObjectIdentifier?) {
        // Ignore items that aren't the one we consider current (e.g. replaced ones).
        guard let currentIndex, let finished, itemIndices[finished] == currentIndex else { return }
        if let track = current { report(.stopped, track: track, position: duration) }

        guard currentIndex + 1 < queue.count else {
            isPlaying = false
            elapsed = 0
            updateNowPlaying()
            return
        }
        // AVQueuePlayer moves on to the buffered next item by itself.
        didMove(to: currentIndex + 1)
    }

    // MARK: Observation

    private func observePlayer() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let finished = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.itemDidFinish(finished) }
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
        // setActive can block for a while: keep it off the main thread.
        Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try? session.setActive(true)
        }
        #endif
    }

    // MARK: Plex timeline

    private func report(_ state: PlexServerClient.PlaybackState, track: PlexMetadata? = nil, position: TimeInterval? = nil) {
        guard let server, let track = track ?? current else { return }
        lastTimelineReport = .now
        let position = position ?? elapsed
        Task { try? await server.reportTimeline(track: track, state: state, position: position) }
    }

    // MARK: Now Playing

    nonisolated private static func metadata(for track: PlexMetadata, artwork: MPMediaItemArtwork?) -> [String: Any] {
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
    private func updateNowPlaying() {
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

    private func loadArtwork() {
        #if os(macOS)
        artworkTask?.cancel()
        guard let track = current else { return }
        artworkTask = Task {
            guard await artwork(for: track) != nil, !Task.isCancelled else { return }
            updateNowPlaying()
        }
        #endif
    }

    private func artwork(for track: PlexMetadata) async -> MPMediaItemArtwork? {
        guard let path = track.artworkPath else { return nil }
        if let cached = artworkCache[path] { return cached }
        guard let url = server?.imageURL(for: path, size: 1000),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let artwork = Self.makeArtwork(from: data) else { return nil }
        if artworkCache.count > 50 { artworkCache.removeAll() }
        artworkCache[path] = artwork
        return artwork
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
    nonisolated private static func registerRemoteCommands(on center: MPRemoteCommandCenter, for model: PlayerModel) {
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
