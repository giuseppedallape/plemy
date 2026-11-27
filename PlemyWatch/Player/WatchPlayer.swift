import AVFoundation
import MediaPlayer
import PlexKit
import UIKit

/// Playback on the Watch, to Bluetooth headphones.
///
/// watchOS only plays long-form audio through Bluetooth: the audio session is activated
/// with the `.longFormAudio` policy, and the system asks for headphones if none are
/// connected. Like on iPhone, only the current and next tracks are loaded in the player.
@Observable
final class WatchPlayer {
    private(set) var queue: [PlexMetadata] = []
    private(set) var index: Int?
    private(set) var isPlaying = false

    var current: PlexMetadata? {
        guard let index, queue.indices.contains(index) else { return nil }
        return queue[index]
    }

    @ObservationIgnored var server: PlexServerClient?
    /// The downloaded file, or a stream at the Watch's streaming quality.
    @ObservationIgnored var urlResolver: ((PlexMetadata) -> URL?)?

    @ObservationIgnored private let player = AVQueuePlayer()
    /// Bumped whenever the queue or position is reset, so slow item preparation
    /// (transcode decision) can't land in a newer queue.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var itemIndices: [ObjectIdentifier: Int] = [:]
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var artwork: (path: String, value: MPMediaItemArtwork)?

    init() {
        player.actionAtItemEnd = .advance
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let finished = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.itemDidFinish(finished) }
        }
        Self.registerRemoteCommands(for: self)
    }

    // MARK: Controls

    func play(_ tracks: [PlexMetadata], startingAt start: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        queue = shuffled ? tracks.shuffled() : tracks
        let first = shuffled ? 0 : min(max(start, 0), tracks.count - 1)
        isPlaying = true
        Task {
            // Asks for headphones when none are connected; nothing plays without a route.
            guard await activateAudioSession() else {
                isPlaying = false
                return
            }
            await load(index: first)
        }
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
            updateNowPlaying()
        } else if current != nil {
            isPlaying = true
            Task {
                guard await activateAudioSession() else {
                    isPlaying = false
                    return
                }
                if player.items().isEmpty, let index {
                    await load(index: index)
                } else {
                    player.play()
                }
                updateNowPlaying()
            }
        }
    }

    func next() {
        guard let index, index + 1 < queue.count else { return }
        if let buffered = player.items().dropFirst().first, itemIndices[ObjectIdentifier(buffered)] == index + 1 {
            player.advanceToNextItem()
            didMove(to: index + 1)
        } else {
            Task { await load(index: index + 1) }
        }
    }

    func previous() {
        guard let index else { return }
        if player.currentTime().seconds > 3 || index == 0 {
            player.seek(to: .zero)
            updateNowPlaying()
        } else {
            Task { await load(index: index - 1) }
        }
    }

    func stop() {
        player.pause()
        generation += 1
        player.removeAllItems()
        itemIndices = [:]
        queue = []
        index = nil
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Engine

    private func activateAudioSession() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            return try await session.activate(options: [])
        } catch {
            return false
        }
    }

    private func load(index: Int) async {
        guard queue.indices.contains(index) else { return }
        generation += 1
        let current = generation
        player.removeAllItems()
        itemIndices = [:]
        self.index = index
        updateNowPlaying()
        guard let item = await makeItem(at: index), generation == current else { return }
        player.insert(item, after: nil)
        if isPlaying { player.play() }
        didMove(to: index)
    }

    private func didMove(to index: Int) {
        self.index = index
        updateNowPlaying()
        loadArtwork()
        bufferNext(after: index)
    }

    /// Keeps the next track loading so it starts without a gap.
    private func bufferNext(after index: Int) {
        let current = generation
        Task {
            let buffered = Set(player.items().compactMap { itemIndices[ObjectIdentifier($0)] })
            guard index + 1 < queue.count, !buffered.contains(index + 1),
                  let item = await makeItem(at: index + 1),
                  generation == current, self.index == index else { return }
            player.insert(item, after: nil)
        }
    }

    private func makeItem(at index: Int) async -> AVPlayerItem? {
        guard queue.indices.contains(index) else { return nil }
        let track = queue[index]
        guard let url = urlResolver?(track) ?? server?.directStreamURL(for: track) else { return nil }
        // Plex only serves a transcode after a decision request for its session.
        if PlexServerClient.isTranscode(url), let server {
            await server.prepareTranscode(url)
        }
        let item = AVPlayerItem(url: url)
        itemIndices[ObjectIdentifier(item)] = index
        return item
    }

    private func itemDidFinish(_ finished: ObjectIdentifier?) {
        guard let index, let finished, itemIndices[finished] == index else { return }
        itemIndices[finished] = nil
        if index + 1 < queue.count {
            didMove(to: index + 1)
        } else {
            isPlaying = false
            updateNowPlaying()
        }
    }

    // MARK: Now Playing (system Now Playing view, Digital Crown volume)

    private func updateNowPlaying() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let duration = track.durationSeconds { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artist = track.artistName { info[MPMediaItemPropertyArtist] = artist }
        if let album = track.parentTitle { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork, artwork.path == track.artworkPath { info[MPMediaItemPropertyArtwork] = artwork.value }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork() {
        guard let path = current?.artworkPath, artwork?.path != path else { return }
        let localFile = DownloadFiles.existingArtworkFile(for: path)
        let remote = server?.imageURL(for: path, size: 300)
        Task {
            var data: Data?
            if let localFile { data = try? Data(contentsOf: localFile) }
            if data == nil, let remote { data = try? await URLSession.shared.data(from: remote).0 }
            guard let data, let image = UIImage(data: data), current?.artworkPath == path else { return }
            artwork = (path, Self.makeArtwork(image))
            updateNowPlaying()
        }
    }

    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    nonisolated private static func registerRemoteCommands(for model: WatchPlayer) {
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.togglePlayPause() }
            return .success
        }
        center.playCommand.addTarget { [weak model] _ in
            Task { @MainActor in if model?.isPlaying == false { model?.togglePlayPause() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak model] _ in
            Task { @MainActor in if model?.isPlaying == true { model?.togglePlayPause() } }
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
    }
}
