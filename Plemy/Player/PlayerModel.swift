import AVFoundation
import MediaPlayer
import PlexKit
import SwiftUI

/// The play queue and transport, on top of our own `AudioEnginePlayer`.
///
/// **Next track.** The engine holds the current track and the one that plays after it
/// (`autoNextID`). `syncBuffer()` tells it after every queue change (reorder, remove,
/// shuffle, repeat…); the engine starts decoding that track before the current one
/// ends and plays the two back to back, without a gap.
///
/// **Time and track changes** come from the samples the engine has actually played,
/// so the position is exact (seeks too) and the move to the next track lands on it.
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

    /// Waiting for audio: opening a track, seeking far, or the network behind.
    private(set) var isBuffering = false

    @ObservationIgnored let engine = AudioEnginePlayer()
    /// Reload attempts per queue entry after a failed load.
    @ObservationIgnored private var loadRetries: [UUID: Int] = [:]

    // MARK: Internals

    @ObservationIgnored var server: PlexServerClient?
    /// Picks how to play a track: the downloaded file, or a stream at the quality the
    /// settings ask for on the current network. Set by the app shell.
    @ObservationIgnored var sourceResolver: ((PlexMetadata) -> ResolvedSource?)?

    struct ResolvedSource {
        let open: @Sendable () async throws -> any AudioTrackSource
        let quality: PlaybackQuality
    }

    /// Normalization and crossfade, read from the settings by the app shell.
    @ObservationIgnored var options: () -> (normalizesVolume: Bool, crossfade: TimeInterval) = { (false, 0) }

    /// The normalization gain applied to each queue entry, in dB (signal path view).
    private(set) var appliedGain: [UUID: Double] = [:]

    var currentAppliedGain: Double? { currentID.flatMap { appliedGain[$0] } }

    /// What the engine actually plays and where it goes.
    var outputFormat: AVAudioFormat? { engine.outputFormat }
    var hardwareSampleRate: Double { engine.hardwareSampleRate }

    /// The quality each queue entry is actually delivered at (for the Now Playing badge).
    private(set) var deliveredQuality: [UUID: PlaybackQuality] = [:]

    var currentDeliveredQuality: PlaybackQuality? {
        currentID.flatMap { deliveredQuality[$0] }
    }

    /// Unshuffled order, to restore when shuffle is turned off.
    @ObservationIgnored private var originalOrder: [QueueEntry]?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var lastTimelineReport = Date.distantPast
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored var artworkTask: Task<Void, Never>?
    /// Keyed by Plex artwork path, so a whole album downloads its cover once.
    @ObservationIgnored var artworkCache: [String: MPMediaItemArtwork] = [:]

    init() {
        Self.registerRemoteCommands(on: .shared(), for: self)
        observeEngine()
        observeAudioSession()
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
        activateAudioSession()
        if engine.currentItemID == nil { startFresh(at: currentID, from: elapsed) }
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
        let time = min(max(time, 0), max(duration - 0.5, 0))
        // Exact, to the sample: the engine jumps straight to the frame holding it.
        engine.seek(to: time)
        elapsed = time
        updateNowPlaying()
        scheduleSave()
    }

    func stop() {
        if current != nil { report(.stopped) }
        engine.stop()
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

    /// Loads `id` into the engine (from `time`), with what plays after it lined up.
    private func startFresh(at id: UUID, from time: TimeInterval = 0) {
        currentID = id
        elapsed = time
        guard let item = makeItem(id, after: nil) else {
            engine.stop()
            didChangeTrack()
            return
        }
        engine.load(item, at: time, next: autoNextID.flatMap { makeItem($0, after: id) })
        if isPlaying { engine.play() }
        didChangeTrack()
    }

    /// Makes `id` current, from its start.
    private func move(to id: UUID) {
        startFresh(at: id)
    }

    /// Tells the engine what plays after the current track.
    private func syncBuffer() {
        guard currentID != nil else { return }
        engine.setNext(autoNextID.flatMap { makeItem($0, after: currentID) })
    }

    /// The engine item for queue entry `id`, played after `previous` (for the crossfade).
    private func makeItem(_ id: UUID, after previous: UUID?) -> AudioEnginePlayer.Item? {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = queue[index]
        let resolved = sourceResolver?(entry.track) ?? server.map {
            ResolvedSource(open: $0.audioSource(for: entry.track, quality: .original, localFile: nil), quality: .original)
        }
        guard let resolved else { return nil }
        deliveredQuality[entry.id] = resolved.quality

        let options = options()
        let album = entry.track.parentRatingKey
        let previousTrack = previous.flatMap { previous in queue.first { $0.id == previous }?.track }
        // Tracks of one album keep their transitions (gapless), whatever the setting.
        let sameAlbumAsPrevious = album != nil && previousTrack?.parentRatingKey == album
        let crossfade = options.crossfade > 0 && previousTrack != nil && !sameAlbumAsPrevious ? options.crossfade : 0
        // Album mode when a neighbour in the queue is from the same album: the album
        // keeps its own balance between tracks.
        let neighbours = [index > 0 ? queue[index - 1] : nil, index + 1 < queue.count ? queue[index + 1] : nil]
        let albumMode = album != nil && neighbours.contains { $0?.track.parentRatingKey == album }

        let base = resolved.open
        guard options.normalizesVolume, let server else {
            appliedGain[id] = nil
            return AudioEnginePlayer.Item(id: id, crossfade: crossfade, open: base)
        }
        let track = entry.track
        let open: @Sendable () async throws -> any AudioTrackSource = { [weak self] in
            async let source = base()
            guard let loudness = await server.loudness(for: track) else { return try await source }
            let db = loudness.gainDB(albumMode: albumMode)
            await self?.recordGain(db, for: id)
            return GainedSource(try await source, gain: Float(pow(10, db / 20)))
        }
        return AudioEnginePlayer.Item(id: id, crossfade: crossfade, open: open)
    }

    private func recordGain(_ db: Double, for id: UUID) {
        appliedGain[id] = db
    }

    /// The engine moved to the next track by itself, without a gap.
    private func engineAdvanced(to id: UUID) {
        // The same id again is Repeat One starting over.
        if let track = current { report(.stopped, track: track, position: duration) }
        currentID = id
        elapsed = 0
        loadRetries[id] = nil
        syncBuffer()
        didChangeTrack()
    }

    /// The last track ended: back to the top, paused, like Apple Music.
    private func engineFinished() {
        if let track = current { report(.stopped, track: track, position: duration) }
        isPlaying = false
        elapsed = 0
        if let first = queue.first { startFresh(at: first.id) }
        updateNowPlaying()
    }

    /// A track that can't load or broke off (for the next track: once the current one
    /// has played out). Typical cause: a dying connection to the server. Reload it from
    /// where it was, twice at most, then move on.
    private func engineFailed(_ id: UUID, _ error: Error) {
        if id != currentID {
            if let track = current { report(.stopped, track: track, position: duration) }
            currentID = id
            elapsed = 0
        }
        let attempts = loadRetries[id, default: 0]
        if attempts < 2 {
            loadRetries[id] = attempts + 1
            let position = elapsed
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard currentID == id else { return }
                startFresh(at: id, from: position)
            }
        } else {
            loadRetries[id] = nil
            if let next = autoNextID, next != id {
                startFresh(at: next)
            } else {
                pause()
            }
        }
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
        startFresh(at: start, from: snapshot.position > 1 ? snapshot.position : 0)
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

    private func observeEngine() {
        engine.onAdvance = { [weak self] id in self?.engineAdvanced(to: id) }
        engine.onFinish = { [weak self] in self?.engineFinished() }
        engine.onFailure = { [weak self] id, error in self?.engineFailed(id, error) }
        engine.onBuffering = { [weak self] buffering in
            guard let self else { return }
            self.isBuffering = buffering
            if !buffering { self.elapsed = self.engine.currentTime }
            self.updateNowPlaying()
        }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard current != nil, isPlaying, !isBuffering else { return }
        elapsed = engine.currentTime
        if Date.now.timeIntervalSince(lastTimelineReport) > 10 {
            report(.playing)
        }
    }

    /// What AVPlayer used to handle by itself: calls and other interruptions, and
    /// headphones being unplugged.
    private func observeAudioSession() {
        #if os(iOS)
        let center = NotificationCenter.default
        sessionObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo
            let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (info?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began:
                    if self.isPlaying {
                        self.pause()
                        self.resumeAfterInterruption = true
                    }
                case .ended:
                    if self.resumeAfterInterruption, options?.contains(.shouldResume) == true { self.resume() }
                    self.resumeAfterInterruption = false
                default:
                    break
                }
            }
        })
        sessionObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated {
                // Headphones out: stop, rather than carry on through the speaker.
                if reason == .oldDeviceUnavailable, self?.isPlaying == true { self?.pause() }
            }
        })
        #endif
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

