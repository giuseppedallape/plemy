import AVFoundation
import MediaPlayer
import PlexKit
import SwiftUI

/// The play queue and transport, on top of `AVQueuePlayer`.
///
/// **Buffering.** The player only ever holds the current item plus the one that
/// should play next, so the next track is already loading when the current one ends.
/// `syncBuffer()` keeps that second item in line with the queue after every change
/// (reorder, remove, shuffle, repeat…) without touching the item that is playing.
///
/// **Skipping** inserts the target right after the current item and advances to it,
/// so the player never empties: no audio gap and no blank system Now Playing widget.
///
/// True gapless and crossfade will need an `AVAudioEngine` back end later.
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

    /// Exposed for AirPlay route pickers.
    @ObservationIgnored let avPlayer = AVQueuePlayer()
    /// Watches each item's loading, to catch the ones that fail (see `itemFailed`).
    @ObservationIgnored private var statusObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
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
    /// Which queue entry each item in the player stands for.
    @ObservationIgnored private var itemEntries: [ObjectIdentifier: UUID] = [:]
    /// Items that finished playing but may still be listed by the player for a moment.
    @ObservationIgnored private var endedItems: Set<ObjectIdentifier> = []
    /// Unshuffled order, to restore when shuffle is turned off.
    @ObservationIgnored private var originalOrder: [QueueEntry]?
    @ObservationIgnored private var timeObserver: Any?
    /// Where a seek in flight is going. Until it lands the player still reports the old
    /// time, which would pull the scrubber back for a moment.
    @ObservationIgnored private var pendingSeek: TimeInterval?
    /// Restores AVPlayer's stall protection a little after a seek.
    @ObservationIgnored private var cautionTask: Task<Void, Never>?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var lastTimelineReport = Date.distantPast
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored var artworkTask: Task<Void, Never>?
    /// Keyed by Plex artwork path, so a whole album downloads its cover once.
    @ObservationIgnored var artworkCache: [String: MPMediaItemArtwork] = [:]
    #if os(iOS)
    @ObservationIgnored let nowPlayingSession: MPNowPlayingSession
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
        if avPlayer.items().isEmpty { startFresh(at: currentID) }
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
        pendingSeek = time
        // After a jump AVPlayer waits to fill a comfortable buffer before playing: ten
        // seconds and more on a hi-res stream Plex is still producing. Play as soon as the
        // first segment is in, then go back to the cautious default.
        avPlayer.automaticallyWaitsToMinimizeStalling = false
        cautionTask?.cancel()
        // Exact: the default tolerance lands tens of seconds off in streamed FLAC while
        // reporting the requested time (the countdown then sat at -0:00 for half a minute).
        avPlayer.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            // A newer seek supersedes this one (finished == false): keep waiting for that.
            guard finished else { return }
            Task { @MainActor in
                guard let self, self.pendingSeek == time else { return }
                self.pendingSeek = nil
                self.cautionTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(8))
                    guard !Task.isCancelled else { return }
                    self?.avPlayer.automaticallyWaitsToMinimizeStalling = true
                }
            }
        }
        elapsed = time
        updateNowPlaying()
        scheduleSave()
    }

    func stop() {
        if current != nil { report(.stopped) }
        avPlayer.pause()
        avPlayer.removeAllItems()
        pendingSeek = nil
        itemEntries = [:]
        endedItems = []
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

    /// Clears the player and starts at `id`. Only for a brand-new queue or recovery:
    /// emptying the player briefly blanks the system Now Playing widgets.
    private func startFresh(at id: UUID) {
        avPlayer.removeAllItems()
        itemEntries = [:]
        statusObservations = [:]
        endedItems = []
        currentID = id
        elapsed = 0
        if let entry = queue.first(where: { $0.id == id }), let item = makeItem(for: entry) {
            avPlayer.insert(item, after: nil)
        }
        syncBuffer()
        if isPlaying { avPlayer.play() }
        didChangeTrack()
    }

    /// Makes `id` current without emptying the player: reuses the buffered item when it
    /// matches, otherwise slots a new item right after the current one and advances.
    private func move(to id: UUID) {
        let live = liveItems
        guard let playing = live.first else {
            startFresh(at: id)
            return
        }
        if let buffered = live.dropFirst().first, itemEntries[ObjectIdentifier(buffered)] == id {
            avPlayer.advanceToNextItem()
        } else if let entry = queue.first(where: { $0.id == id }), let item = makeItem(for: entry) {
            avPlayer.insert(item, after: playing)
            avPlayer.advanceToNextItem()
        } else {
            startFresh(at: id)
            return
        }
        currentID = id
        elapsed = 0
        syncBuffer()
        if isPlaying { avPlayer.play() }
        didChangeTrack()
    }

    /// Player items that haven't finished yet.
    private var liveItems: [AVPlayerItem] {
        avPlayer.items().filter { !endedItems.contains(ObjectIdentifier($0)) }
    }

    /// Brings the player's items in line with the queue: `[current, autoNext]`.
    private func syncBuffer() {
        let all = Set(avPlayer.items().map(ObjectIdentifier.init))
        itemEntries = itemEntries.filter { all.contains($0.key) }
        endedItems.formIntersection(all)

        let live = liveItems
        guard let playing = live.first else { return }
        let wanted = autoNextID
        var kept = false
        for item in live.dropFirst() {
            if !kept, let wanted, itemEntries[ObjectIdentifier(item)] == wanted {
                kept = true
            } else {
                avPlayer.remove(item)
                itemEntries[ObjectIdentifier(item)] = nil
            }
        }
        if !kept, let wanted, let entry = queue.first(where: { $0.id == wanted }),
           let item = makeItem(for: entry) {
            avPlayer.insert(item, after: playing)
        }
    }

    private func makeItem(for entry: QueueEntry) -> AVPlayerItem? {
        let resolved = urlResolver?(entry.track)
            ?? server?.directStreamURL(for: entry.track).map { (url: $0, quality: PlaybackQuality.original) }
        guard let (url, quality) = resolved else { return nil }
        deliveredQuality[entry.id] = quality
        let item = PlexTranscodeLoader.handles(url)
            ? AVPlayerItem(asset: transcodeLoader.asset(for: url))
            : AVPlayerItem(asset: AVURLAsset(url: url, options: [
                // Exact seeking in FLAC needs the whole file read: instant for a downloaded
                // file, far too slow over the network (playback wouldn't start).
                AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL,
            ]))
        item.preferredForwardBufferDuration = 30
        itemEntries[ObjectIdentifier(item)] = entry.id
        statusObservations[ObjectIdentifier(item)] = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.itemFailed(item) }
        }
        attachNowPlayingMetadata(to: item, track: entry.track)
        return item
    }

    /// An item that can't load. AVQueuePlayer drops it silently and plays the next one,
    /// which would leave the old track's title on screen. Typical cause: starting a new
    /// queue cancels the previous stream, and the next request lands on that dying
    /// connection to the server (NSURLErrorNetworkConnectionLost, seen on device).
    /// So: reload it, twice at most, then skip to the next track for real.
    private func itemFailed(_ item: AVPlayerItem) {
        let key = ObjectIdentifier(item)
        statusObservations[key] = nil
        guard let entryID = itemEntries[key] else { return }
        let attempts = loadRetries[entryID, default: 0]

        guard entryID == currentID else {
            // The buffered next track: drop it and buffer it again.
            avPlayer.remove(item)
            itemEntries[key] = nil
            if attempts < 2 {
                loadRetries[entryID] = attempts + 1
                syncBuffer()
            }
            return
        }

        if attempts < 2 {
            loadRetries[entryID] = attempts + 1
            let position = elapsed
            // Silence the next track the queue player has jumped to meanwhile.
            avPlayer.pause()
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

    private func itemDidFinish(_ finished: ObjectIdentifier?) {
        guard let finished, let finishedID = itemEntries[finished], finishedID == currentID else { return }
        endedItems.insert(finished)
        if let track = current { report(.stopped, track: track, position: duration) }

        guard let nextID = autoNextID else {
            // End of the queue: back to the top, paused, like Apple Music.
            isPlaying = false
            elapsed = 0
            avPlayer.pause()
            if let first = queue.first { startFresh(at: first.id) }
            return
        }
        // AVQueuePlayer moves on to the buffered item by itself.
        currentID = nextID
        elapsed = 0
        syncBuffer()
        didChangeTrack()
    }

    private func didChangeTrack() {
        pendingSeek = nil
        cautionTask?.cancel()
        avPlayer.automaticallyWaitsToMinimizeStalling = true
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

    private func observePlayer() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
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
        guard seconds.isFinite, current != nil, pendingSeek == nil else { return }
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

