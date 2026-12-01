import AVFoundation
import MediaPlayer
import PlexKit
import SwiftUI

/// The play queue and transport, on top of `PlaybackEngine` (two players taking turns,
/// for gapless playback and crossfade).
///
/// **Buffering.** The engine holds the current item plus the one that should play
/// next, already loading. `syncBuffer()` keeps that second item in line with the queue
/// after every change (reorder, remove, shuffle, repeat…) without touching the item
/// that is playing.
///
/// **Crossfade** (`crossfade` seconds, 0 = off) is skipped between consecutive tracks
/// of the same album, which stay gapless: live and concept albums flow as recorded.
@Observable
final class PlayerModel {

    // MARK: State

    private(set) var queue: [QueueEntry] = []
    private(set) var currentID: UUID?
    private(set) var isPlaying = false
    private(set) var elapsed: TimeInterval = 0
    private(set) var isShuffled = false
    private(set) var notice: QueueNotice?

    var repeatMode: RepeatMode = .off {
        didSet {
            syncBuffer()
            scheduleSave()
        }
    }

    var currentIndex: Int? {
        guard let currentID else { return nil }
        return queue.firstIndex { $0.id == currentID }
    }

    var current: PlexMetadata? {
        currentIndex.map { queue[$0].track }
    }

    /// Entries after the current one, in play order.
    var upNext: [QueueEntry] {
        guard let currentIndex else { return [] }
        return Array(queue[(currentIndex + 1)...])
    }

    var duration: TimeInterval { current?.durationSeconds ?? 0 }
    var hasNext: Bool { skipTargetID != nil }

    /// Overlap between tracks of different albums, in seconds (0 = off). Remembered.
    var crossfade: TimeInterval = UserDefaults.standard.double(forKey: "playback.crossfade") {
        didSet {
            UserDefaults.standard.set(crossfade, forKey: "playback.crossfade")
            syncBuffer()
        }
    }

    /// The crossfade length used when it's on (kept while it's off).
    var crossfadeLength: TimeInterval = UserDefaults.standard.object(forKey: "playback.crossfadeLength") as? TimeInterval ?? 6 {
        didSet {
            UserDefaults.standard.set(crossfadeLength, forKey: "playback.crossfadeLength")
            if crossfade > 0 { crossfade = crossfadeLength }
        }
    }

    var isCrossfadeOn: Bool {
        get { crossfade > 0 }
        set { crossfade = newValue ? crossfadeLength : 0 }
    }

    @ObservationIgnored let engine = PlaybackEngine()
    /// The player the current track is on, for AirPlay route pickers.
    var routePlayer: AVPlayer { engine.current }
    /// Reload attempts per queue entry after a failed load.
    @ObservationIgnored private var loadRetries: [UUID: Int] = [:]

    // MARK: Internals

    @ObservationIgnored var server: PlexServerClient?
    /// Picks how to play a track: the downloaded file, or a stream at the quality the
    /// settings ask for on the current network. Set by the app shell.
    @ObservationIgnored var urlResolver: ((PlexMetadata) -> (url: URL, quality: PlaybackQuality)?)?

    /// The quality each queue entry is actually delivered at (for the Now Playing badge).
    private(set) var deliveredQuality: [UUID: PlaybackQuality] = [:]

    var currentDeliveredQuality: PlaybackQuality? {
        currentID.flatMap { deliveredQuality[$0] }
    }

    @ObservationIgnored private let transcodeLoader = PlexTranscodeLoader()
    /// Unshuffled order, to restore when shuffle is turned off.
    @ObservationIgnored private var originalOrder: [QueueEntry]?
    @ObservationIgnored private var lastTimelineReport = Date.distantPast
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored var artworkTask: Task<Void, Never>?
    /// Keyed by Plex artwork path, so a whole album downloads its cover once.
    @ObservationIgnored var artworkCache: [String: MPMediaItemArtwork] = [:]
    #if os(iOS)
    @ObservationIgnored let nowPlayingSession: MPNowPlayingSession
    #endif

    init() {
        #if os(iOS)
        nowPlayingSession = MPNowPlayingSession(players: engine.allPlayers)
        nowPlayingSession.automaticallyPublishesNowPlayingInfo = true
        Self.registerRemoteCommands(on: nowPlayingSession.remoteCommandCenter, for: self)
        #else
        Self.registerRemoteCommands(on: .shared(), for: self)
        #endif
        connectEngine()
    }

    func attach(to server: PlexServerClient) {
        if self.server?.baseURL != server.baseURL { stop() }
        self.server = server
    }

    // MARK: Starting playback

    /// Replaces the queue and starts playing.
    func play(_ tracks: [PlexMetadata], startingAt index: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        loadRetries = [:]
        let entries = tracks.map(QueueEntry.init)
        if shuffled {
            originalOrder = entries
            queue = entries.shuffled()
            isShuffled = true
            startFresh(at: queue[0].id)
        } else {
            originalOrder = nil
            queue = entries
            isShuffled = false
            startFresh(at: entries[min(max(index, 0), entries.count - 1)].id)
        }
        resume()
    }

    // MARK: Transport

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard let currentID else { return }
        if !engine.hasCurrentItem { startFresh(at: currentID) }
        activateAudioSession()
        #if os(iOS)
        nowPlayingSession.becomeActiveIfPossible()
        #endif
        engine.play()
        isPlaying = true
        updateNowPlaying()
        report(.playing)
    }

    func pause() {
        engine.pause()
        isPlaying = false
        updateNowPlaying()
        report(.paused)
        scheduleSave()
    }

    func next() {
        guard let target = skipTargetID else { return }
        report(.stopped)
        move(to: target)
    }

    /// Restarts the track after 3 seconds, otherwise goes to the previous one (like Apple Music).
    func previous() {
        guard let currentIndex else { return }
        if elapsed > 3 || (currentIndex == 0 && repeatMode != .all) {
            seek(to: 0)
            return
        }
        let target = currentIndex > 0 ? queue[currentIndex - 1].id : queue[queue.count - 1].id
        report(.stopped)
        move(to: target)
    }

    func seek(to time: TimeInterval) {
        engine.seek(to: time)
        elapsed = time
        updateNowPlaying()
        scheduleSave()
    }

    func stop() {
        if current != nil { report(.stopped) }
        engine.reset()
        queue = []
        originalOrder = nil
        currentID = nil
        isShuffled = false
        isPlaying = false
        elapsed = 0
        updateNowPlaying()
    }

    // MARK: Queue editing

    /// Plays a queue entry right away (e.g. tapped in the Up Next list).
    func jump(to id: UUID) {
        guard id != currentID, queue.contains(where: { $0.id == id }) else { return }
        report(.stopped)
        move(to: id)
        if !isPlaying { resume() }
    }

    func playNext(_ tracks: [PlexMetadata]) {
        guard !tracks.isEmpty else { return }
        guard let currentIndex, let currentID else {
            play(tracks)
            return
        }
        let entries = tracks.map(QueueEntry.init)
        queue.insert(contentsOf: entries, at: currentIndex + 1)
        if let position = originalOrder?.firstIndex(where: { $0.id == currentID }) {
            originalOrder?.insert(contentsOf: entries, at: position + 1)
        }
        syncBuffer()
        scheduleSave()
        notice = QueueNotice(kind: .playNext)
    }

    func addToQueue(_ tracks: [PlexMetadata]) {
        guard !tracks.isEmpty else { return }
        guard currentID != nil else {
            play(tracks)
            return
        }
        let entries = tracks.map(QueueEntry.init)
        queue.append(contentsOf: entries)
        originalOrder?.append(contentsOf: entries)
        syncBuffer()
        scheduleSave()
        notice = QueueNotice(kind: .addedToQueue)
    }

    /// Reorders within Up Next. Offsets are relative to `upNext`.
    func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let currentIndex else { return }
        let base = currentIndex + 1
        queue.move(fromOffsets: IndexSet(source.map { $0 + base }), toOffset: destination + base)
        syncBuffer()
        scheduleSave()
    }

    /// Removes from Up Next. Offsets are relative to `upNext`.
    func removeUpNext(atOffsets offsets: IndexSet) {
        guard let currentIndex else { return }
        let removed = Set(offsets.map { queue[$0 + currentIndex + 1].id })
        queue.removeAll { removed.contains($0.id) }
        originalOrder?.removeAll { removed.contains($0.id) }
        syncBuffer()
        scheduleSave()
    }

    func clearUpNext() {
        guard let currentIndex else { return }
        let removed = Set(queue[(currentIndex + 1)...].map(\.id))
        queue.removeSubrange((currentIndex + 1)...)
        originalOrder?.removeAll { removed.contains($0.id) }
        syncBuffer()
        scheduleSave()
    }

    /// Shuffles what's left to play; turning it off restores the original order.
    func toggleShuffle() {
        guard let currentIndex, let currentID else {
            isShuffled.toggle()
            return
        }
        if isShuffled {
            if let original = originalOrder {
                let alive = Set(queue.map(\.id))
                queue = original.filter { alive.contains($0.id) }
            }
            originalOrder = nil
            isShuffled = false
        } else {
            originalOrder = queue
            let rest = queue[(currentIndex + 1)...].shuffled()
            queue = Array(queue[...currentIndex]) + rest
            isShuffled = true
        }
        // The current entry stays current in either order.
        self.currentID = currentID
        syncBuffer()
        scheduleSave()
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    /// Confirmation HUD for actions that aren't queue edits (e.g. sent to the Watch).
    func showNotice(_ kind: QueueNotice.Kind) {
        notice = QueueNotice(kind: kind)
    }

    func dismissNotice(_ id: UUID) {
        if notice?.id == id { notice = nil }
    }

    // MARK: Engine

    /// What plays after the current entry when it ends, honoring repeat.
    private var autoNextID: UUID? {
        guard let currentIndex else { return nil }
        if repeatMode == .one { return queue[currentIndex].id }
        return skipTargetID
    }

    /// What the Next button goes to (Repeat One doesn't stop a manual skip).
    private var skipTargetID: UUID? {
        guard let currentIndex else { return nil }
        if currentIndex + 1 < queue.count { return queue[currentIndex + 1].id }
        if repeatMode != .off, let first = queue.first { return first.id }
        return nil
    }

    /// Starts the queue at `id` from scratch (new queue, recovery, jump without a
    /// loaded next track).
    private func startFresh(at id: UUID) {
        currentID = id
        elapsed = 0
        let item = queue.first(where: { $0.id == id }).flatMap(makeItem)
        engine.setCurrent(item, entry: id)
        syncBuffer()
        didChangeTrack()
    }

    /// Makes `id` current: the loaded next track takes over at once when it's the one,
    /// otherwise a new item replaces the current one.
    private func move(to id: UUID) {
        if engine.nextEntry == id, engine.skipToNext() {
            currentID = id
            elapsed = 0
            syncBuffer()
            didChangeTrack()
        } else {
            startFresh(at: id)
        }
    }

    /// Loads what plays next (honoring repeat) into the engine, and how to get there:
    /// gapless within an album, crossfade otherwise.
    private func syncBuffer() {
        guard let currentIndex else { return }
        let wanted = autoNextID
        if engine.nextEntry != wanted {
            let item = wanted.flatMap { id in queue.first(where: { $0.id == id }) }.flatMap(makeItem)
            engine.setNext(item, entry: wanted)
        }
        let next = wanted.flatMap { id in queue.first(where: { $0.id == id })?.track }
        engine.nextCrossfade = next.map { Self.isAlbumContinuation(from: queue[currentIndex].track, to: $0) } == true ? 0 : crossfade
    }

    /// The next track of the same album, in order: these play gapless even with crossfade.
    private static func isAlbumContinuation(from track: PlexMetadata, to next: PlexMetadata) -> Bool {
        guard let album = track.parentRatingKey, album == next.parentRatingKey,
              let index = track.index, let nextIndex = next.index else { return false }
        return nextIndex == index + 1 && (track.parentIndex ?? 1) == (next.parentIndex ?? 1)
            || nextIndex == 1 && (next.parentIndex ?? 1) == (track.parentIndex ?? 1) + 1
    }

    private func makeItem(for entry: QueueEntry) -> AVPlayerItem? {
        let resolved = urlResolver?(entry.track)
            ?? server?.directStreamURL(for: entry.track).map { (url: $0, quality: PlaybackQuality.original) }
        guard let (url, quality) = resolved else { return nil }
        deliveredQuality[entry.id] = quality
        let item = PlexTranscodeLoader.handles(url)
            ? AVPlayerItem(asset: transcodeLoader.asset(for: url))
            : AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 30
        attachNowPlayingMetadata(to: item, track: entry.track)
        return item
    }

    /// An item that can't load. Typical cause: starting a new queue cancels the previous
    /// stream, and the next request lands on that dying connection to the server
    /// (NSURLErrorNetworkConnectionLost, seen on device). So: reload it, twice at most,
    /// then move on to the next track for real.
    private func itemFailed(_ entryID: UUID, isCurrent: Bool) {
        let attempts = loadRetries[entryID, default: 0]
        guard isCurrent else {
            // The waiting next track: load it again.
            if attempts < 2 {
                loadRetries[entryID] = attempts + 1
                syncBuffer()
            }
            return
        }
        guard entryID == currentID else { return }
        if attempts < 2 {
            loadRetries[entryID] = attempts + 1
            let position = elapsed
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard currentID == entryID else { return }
                startFresh(at: entryID)
                if position > 1 { seek(to: position) }
            }
        } else if let next = autoNextID {
            loadRetries[entryID] = nil
            startFresh(at: next)
        } else {
            loadRetries[entryID] = nil
            pause()
        }
    }

    /// The engine moved on to the next track by itself (end of track, crossfade).
    private func engineAdvanced(to entryID: UUID) {
        if let track = current { report(.stopped, track: track, position: duration) }
        currentID = entryID
        elapsed = 0
        syncBuffer()
        didChangeTrack()
    }

    /// The last track ended: back to the top, paused, like Apple Music.
    private func engineReachedEnd() {
        if let track = current { report(.stopped, track: track, position: duration) }
        isPlaying = false
        elapsed = 0
        engine.pause()
        if let first = queue.first { startFresh(at: first.id) }
    }

    private func didChangeTrack() {
        updateNowPlaying()
        loadArtwork()
        if isPlaying { report(.playing) }
        scheduleSave()
    }

    // MARK: Persistence

    /// Brings back the last queue, paused at the saved position. Only if nothing is
    /// playing yet and the queue belongs to this server.
    func restoreQueue(for serverID: String) async {
        guard currentID == nil, let snapshot = await QueueStore.read(),
              snapshot.serverID == serverID, !snapshot.entries.isEmpty, currentID == nil else { return }
        queue = snapshot.entries
        originalOrder = snapshot.originalOrder
        isShuffled = snapshot.isShuffled
        repeatMode = snapshot.repeatMode
        isPlaying = false
        let start = snapshot.entries.contains { $0.id == snapshot.currentID } ? snapshot.currentID : snapshot.entries[0].id
        startFresh(at: start)
        if snapshot.position > 1 { seek(to: snapshot.position) }
    }

    /// Saves right away (e.g. when the app goes to the background).
    func saveNow() {
        saveTask?.cancel()
        guard let snapshot = snapshot() else { return }
        Task { await QueueStore.write(snapshot) }
    }

    /// Coalesces bursts of changes (dragging in the queue, skipping) into one write.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let snapshot = snapshot() else { return }
            await QueueStore.write(snapshot)
        }
    }

    private func snapshot() -> QueueSnapshot? {
        guard let server, let currentID, !queue.isEmpty else { return nil }
        return QueueSnapshot(
            serverID: server.machineIdentifier,
            entries: queue,
            currentID: currentID,
            position: elapsed,
            repeatMode: repeatMode,
            isShuffled: isShuffled,
            originalOrder: originalOrder
        )
    }

    // MARK: Observation

    private func connectEngine() {
        engine.onTime = { [weak self] seconds in self?.tick(seconds) }
        engine.onAdvance = { [weak self] entry in self?.engineAdvanced(to: entry) }
        engine.onEnd = { [weak self] in self?.engineReachedEnd() }
        engine.onFailure = { [weak self] entry, isCurrent in self?.itemFailed(entry, isCurrent: isCurrent) }
        #if os(iOS)
        // The session publishes the first player's Now Playing info: keep the current one first.
        engine.onSwap = { [weak self] _, old in
            guard let session = self?.nowPlayingSession else { return }
            session.removePlayer(old)
            session.addPlayer(old)
        }
        #endif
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
}
