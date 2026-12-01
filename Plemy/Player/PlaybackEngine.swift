import AVFoundation

/// Gapless playback and crossfade on two `AVPlayer`s taking turns.
///
/// An `AVQueuePlayer` leaves a short gap between items. Here the current track plays on
/// one player while the next one waits on the other, loaded. Two seconds before the end
/// the waiting player is prerolled and told to start at the exact host-clock instant
/// the current item runs out (`setRate(_:time:atHostTime:)`): no gap. With a crossfade,
/// it starts that many seconds earlier instead, and the two volumes cross.
///
/// The engine knows queue entries only by ID; `PlayerModel` decides what plays.
final class PlaybackEngine {
    private let players = [AVPlayer(), AVPlayer()]
    private var active = 0

    /// The player for the current track.
    var current: AVPlayer { players[active] }
    private var waiting: AVPlayer { players[1 - active] }
    /// Both players, for the system Now Playing session.
    var allPlayers: [AVPlayer] { players }

    private(set) var currentEntry: UUID?
    private(set) var nextEntry: UUID?
    /// Overlap for the coming transition, in seconds; 0 is gapless.
    var nextCrossfade: TimeInterval = 0

    /// The next entry took over by itself (end of track or crossfade start).
    var onAdvance: (UUID) -> Void = { _ in }
    /// The current track ran out with nothing after it.
    var onEnd: () -> Void = {}
    /// An item couldn't load: its entry, and whether it's the current one.
    var onFailure: (UUID, Bool) -> Void = { _, _ in }
    /// The current player's position, a few times a second.
    var onTime: (TimeInterval) -> Void = { _ in }
    /// Roles swapped: the new current player and the old one.
    var onSwap: (AVPlayer, AVPlayer) -> Void = { _, _ in }

    private enum Transition {
        case none
        /// The waiting player starts by itself at the current item's end.
        case scheduled
        /// The old player fades out while the new current one fades in.
        case fading(from: AVPlayer, task: Task<Void, Never>)
    }

    private var transition = Transition.none
    private var isPlaying = false
    /// Next track asked for while a crossfade still uses the other player.
    private var pendingNext: (item: AVPlayerItem?, entry: UUID?)?
    private var entries: [ObjectIdentifier: UUID] = [:]
    private var statusObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var timeObservers: [Any] = []
    private var endObserver: NSObjectProtocol?

    init() {
        for player in players {
            player.actionAtItemEnd = .pause
            let observer = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
            ) { [weak self, weak player] time in
                MainActor.assumeIsolated {
                    guard let self, let player, player === self.current else { return }
                    self.tick(time.seconds)
                }
            }
            timeObservers.append(observer)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let item = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.itemEnded(item) }
        }
    }

    var hasCurrentItem: Bool { current.currentItem != nil }

    var currentTime: TimeInterval {
        let seconds = current.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }

    // MARK: Control

    /// Replaces the current track right away.
    func setCurrent(_ item: AVPlayerItem?, entry: UUID?) {
        finishTransitionNow()
        watch(item, entry: entry)
        current.replaceCurrentItem(with: item)
        current.volume = 1
        currentEntry = item == nil ? nil : entry
        if isPlaying { current.play() }
    }

    /// Loads what plays after the current track (nil clears it).
    func setNext(_ item: AVPlayerItem?, entry: UUID?) {
        if case .fading = transition {
            pendingNext = (item, entry)
            return
        }
        cancelScheduledStart()
        watch(item, entry: entry)
        waiting.replaceCurrentItem(with: item)
        waiting.volume = 1
        nextEntry = item == nil ? nil : entry
    }

    /// Jumps to the loaded next track at once. False when there isn't one.
    func skipToNext() -> Bool {
        finishTransitionNow()
        guard nextEntry != nil, waiting.currentItem != nil else { return false }
        cancelScheduledStart()
        let old = current
        old.pause()
        swapRoles(notify: false)
        old.replaceCurrentItem(with: nil)
        current.volume = 1
        if isPlaying { current.play() }
        return true
    }

    func play() {
        isPlaying = true
        current.play()
        if case .fading(let from, _) = transition { from.play() }
    }

    func pause() {
        isPlaying = false
        finishTransitionNow()
        cancelScheduledStart()
        current.pause()
    }

    func seek(to time: TimeInterval) {
        finishTransitionNow()
        cancelScheduledStart()
        current.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func reset() {
        isPlaying = false
        finishTransitionNow()
        for player in players {
            player.pause()
            player.replaceCurrentItem(with: nil)
            player.volume = 1
        }
        entries = [:]
        statusObservations = [:]
        currentEntry = nil
        nextEntry = nil
    }

    // MARK: Transitions

    private func tick(_ time: TimeInterval) {
        guard time.isFinite else { return }
        onTime(time)
        guard isPlaying, case .none = transition, nextEntry != nil,
              let item = current.currentItem, waiting.currentItem?.status == .readyToPlay else { return }
        let duration = item.duration.seconds
        guard duration.isFinite, duration > 0 else { return }
        let remaining = duration - time
        if nextCrossfade > 0 {
            if remaining <= nextCrossfade { startCrossfade(over: max(remaining, 0.5)) }
        } else if remaining <= 2 {
            scheduleGaplessStart(at: item.duration, of: item)
        }
    }

    /// Starts the waiting player at the host-clock instant the current item ends.
    private func scheduleGaplessStart(at end: CMTime, of item: AVPlayerItem) {
        guard let timebase = item.timebase else { return }
        transition = .scheduled
        let next = waiting
        // Required by setRate(_:time:atHostTime:); restored once it plays.
        next.automaticallyWaitsToMinimizeStalling = false
        next.preroll(atRate: 1) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .scheduled = self.transition, next === self.waiting,
                      self.isPlaying, next.currentItem?.status == .readyToPlay else { return }
                let hostTime = CMSyncConvertTime(end, from: timebase, to: CMClockGetHostTimeClock())
                next.setRate(1, time: .zero, atHostTime: hostTime)
            }
        }
    }

    /// The current item reached its end.
    private func itemEnded(_ item: ObjectIdentifier?) {
        guard let item, let playing = current.currentItem, item == ObjectIdentifier(playing) else { return }
        guard nextEntry != nil, waiting.currentItem != nil else {
            onEnd()
            return
        }
        let wasScheduled = if case .scheduled = transition { true } else { false }
        transition = .none
        let old = current
        swapRoles()
        // If the precise start didn't happen in time (not ready yet), start now.
        if !wasScheduled || current.rate == 0 { current.play() }
        current.automaticallyWaitsToMinimizeStalling = true
        old.replaceCurrentItem(with: nil)
    }

    /// Overlaps the next track with the end of the current one.
    private func startCrossfade(over duration: TimeInterval) {
        let old = current
        let new = waiting
        new.volume = 0
        new.play()
        let task = Task { [weak self] in
            let start = ContinuousClock.now
            let total = Duration.seconds(duration)
            while !Task.isCancelled {
                let progress = min((ContinuousClock.now - start) / total, 1)
                // Equal power: the sum sounds level all the way through.
                old.volume = Float(cos(progress * .pi / 2))
                new.volume = Float(sin(progress * .pi / 2))
                if progress >= 1 { break }
                try? await Task.sleep(for: .milliseconds(33))
            }
            guard !Task.isCancelled else { return }
            self?.endFade()
        }
        transition = .fading(from: old, task: task)
        // The new track is the current one from now on (title, position, controls).
        swapRoles()
    }

    private func endFade() {
        guard case .fading(let from, _) = transition else { return }
        transition = .none
        from.pause()
        from.replaceCurrentItem(with: nil)
        from.volume = 1
        current.volume = 1
        if let pending = pendingNext {
            pendingNext = nil
            setNext(pending.item, entry: pending.entry)
        }
    }

    /// Cuts a crossfade short (pause, seek, skip): old track stopped, new one at full volume.
    private func finishTransitionNow() {
        guard case .fading(_, let task) = transition else { return }
        task.cancel()
        endFade()
    }

    /// Takes back a precise start that hasn't happened yet.
    private func cancelScheduledStart() {
        guard case .scheduled = transition else { return }
        transition = .none
        waiting.pause()
        waiting.seek(to: .zero)
        waiting.automaticallyWaitsToMinimizeStalling = true
    }

    /// `notify`: tell the model the next entry took over by itself (not for a skip the
    /// model asked for).
    private func swapRoles(notify: Bool = true) {
        let old = current
        active = 1 - active
        currentEntry = nextEntry
        nextEntry = nil
        onSwap(current, old)
        if notify, let entry = currentEntry { onAdvance(entry) }
    }

    // MARK: Failures

    private func watch(_ item: AVPlayerItem?, entry: UUID?) {
        guard let item, let entry else { return }
        let key = ObjectIdentifier(item)
        entries[key] = entry
        statusObservations[key] = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.itemFailed(item) }
        }
    }

    private func itemFailed(_ item: AVPlayerItem) {
        let key = ObjectIdentifier(item)
        statusObservations[key] = nil
        guard let entry = entries.removeValue(forKey: key) else { return }
        if item === current.currentItem {
            onFailure(entry, true)
        } else if item === waiting.currentItem {
            cancelScheduledStart()
            waiting.replaceCurrentItem(with: nil)
            nextEntry = nil
            onFailure(entry, false)
        }
    }
}
