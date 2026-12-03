#if !os(watchOS)
import AVFoundation

/// Plays a current track and the one after it through `AVAudioEngine`, gaplessly.
///
/// **Timeline.** Buffers are scheduled back to back on one player node, and every track
/// boundary is recorded as the node sample where it starts. The node's playback sample
/// then says, exactly, which track is playing and where: the transition to the next
/// track is found there, not guessed from a timer.
///
/// **Buffering.** Each track decodes up to `BufferedTrack.aheadLimit` seconds ahead;
/// only a couple of seconds are handed to the node, so a change of next track rarely
/// has to undo anything. If the network falls behind, the node pauses just before it
/// runs dry (a starved node keeps counting samples and the timeline would drift).
///
/// **Formats.** Tracks with the same format follow each other without a gap. A different
/// sample rate or channel count waits for the current track to finish playing, then
/// reconnects the node.
@MainActor
public final class AudioEnginePlayer {
    public struct Item: Sendable {
        public let id: UUID
        public let open: @Sendable () async throws -> any AudioTrackSource

        public init(id: UUID, open: @escaping @Sendable () async throws -> any AudioTrackSource) {
            self.id = id
            self.open = open
        }
    }

    // MARK: Callbacks

    /// Another track started playing (gapless or after a format change).
    public var onAdvance: ((UUID) -> Void)?
    /// The last track played to its end.
    public var onFinish: (() -> Void)?
    public var onFailure: ((UUID, Error) -> Void)?
    /// Waiting for audio (opening, seeking far, or the network behind).
    public var onBuffering: ((Bool) -> Void)?

    // MARK: State

    public private(set) var isPlaying = false
    public private(set) var isBuffering = false {
        didSet { if isBuffering != oldValue { onBuffering?(isBuffering) } }
    }
    public var currentItemID: UUID? { segment(at: playedSample)?.itemID ?? lineup.first?.item.id }

    /// Seconds into the current track.
    public var currentTime: TimeInterval {
        guard isPlaying || isBuffering, let segment = segment(at: playedSample) else { return heldTime }
        return segment.itemTime + Double(playedSample - segment.nodeSample) / segment.rate
    }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var connectedFormat: AVAudioFormat?

    /// The current track and the one after it, in play order. A track is opened (and
    /// starts decoding) when it's first needed.
    private struct Entry {
        let item: Item
        var track: BufferedTrack?
    }
    private var lineup: [Entry] = []
    /// Which entry of `lineup` is being scheduled on the node: 0, or 1 once the current
    /// track is all scheduled and the next one follows it.
    private var feedIndex = 0

    private struct Segment {
        var nodeSample: Int64
        var itemID: UUID
        var itemTime: TimeInterval
        var rate: Double
    }
    /// Where each scheduled track starts on the node, oldest first.
    private var segments: [Segment] = []
    /// Node samples scheduled so far.
    private var scheduledEnd: Int64 = 0
    private var lastPlayed: Int64 = 0
    /// Every track has been scheduled to its end.
    private var allScheduled = false
    /// Time shown while nothing plays (paused before the first render, while seeking).
    private var heldTime: TimeInterval = 0
    private var lastReportedItem: UUID?
    private var pendingFailure: (UUID, Error)?

    private var producer: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var generation = 0

    private let scheduleAhead: TimeInterval = 2
    private let lowWater: TimeInterval = 0.25
    private let resumeAt: TimeInterval = 1

    /// Renders into memory instead of the speakers (tests).
    private let offlineFormat: AVAudioFormat?

    public convenience init() {
        self.init(offlineFormat: nil)
    }

    init(offlineFormat: AVAudioFormat?) {
        self.offlineFormat = offlineFormat
        engine.attach(node)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engineConfigurationChanged() }
        }
    }

    // MARK: Queue

    /// Replaces everything: plays `item` from `time`, with `next` lined up after it.
    public func load(_ item: Item, at time: TimeInterval = 0, next: Item? = nil) {
        reset()
        heldTime = time
        lastReportedItem = item.id
        lineup = [Entry(item: item, track: open(item, at: time))]
        if let next { lineup.append(Entry(item: next)) }
        startProducer(at: time)
    }

    /// Changes what plays after the current track, keeping the current one going.
    public func setNext(_ item: Item?) {
        guard item?.id != (lineup.count > 1 ? lineup[1].item.id : nil) else { return }
        guard !lineup.isEmpty else { return }
        let alreadyFed = feedIndex > 0
        if lineup.count > 1 {
            Self.close(lineup.removeLast().track)
        }
        if let item { lineup.append(Entry(item: item)) }
        if alreadyFed {
            // The old next track is already on the node: replay the current one from here.
            feedIndex = 0
            restartCurrent(at: currentTime)
        }
    }

    public func play() {
        guard !isPlaying else { return }
        isPlaying = true
        startEngine()
        if !isBuffering { node.play() }
        startTicker()
    }

    public func pause() {
        guard isPlaying else { return }
        heldTime = currentTime
        isPlaying = false
        node.pause()
    }

    /// Jumps within the current track, to the exact sample.
    public func seek(to time: TimeInterval) {
        restartCurrent(at: time)
    }

    public func stop() {
        reset()
        heldTime = 0
        engine.stop()
    }

    // MARK: Producer

    /// Replays the current track from `time`, reusing its open decoder.
    private func restartCurrent(at time: TimeInterval) {
        guard !lineup.isEmpty else { return }
        reset(keepingLineup: true)
        // A next track already partly scheduled lost those buffers: reopen it from its start.
        if feedIndex > 0, lineup.count > 1 {
            Self.close(lineup[1].track)
            lineup[1].track = nil
        }
        feedIndex = 0
        heldTime = time
        lastReportedItem = lineup[0].item.id
        if lineup[0].track == nil { lineup[0].track = open(lineup[0].item, at: time) }
        // The producer seeks first: until then the track still holds what it decoded
        // before (even "ended", near the end), and must not be read.
        startProducer(at: time, seekFirst: true)
    }

    private func reset(keepingLineup: Bool = false) {
        generation += 1
        producer?.cancel()
        producer = nil
        node.stop()
        if !keepingLineup {
            for entry in lineup { Self.close(entry.track) }
            lineup = []
            feedIndex = 0
        }
        segments = []
        scheduledEnd = 0
        lastPlayed = 0
        allScheduled = false
        pendingFailure = nil
        isBuffering = false
    }

    private func open(_ item: Item, at time: TimeInterval = 0) -> BufferedTrack {
        let track = BufferedTrack(id: item.id, open: item.open)
        Task { await track.start(at: time) }
        return track
    }

    private static func close(_ track: BufferedTrack?) {
        guard let track else { return }
        Task { await track.cancel() }
    }

    private func startProducer(at time: TimeInterval, seekFirst: Bool = false) {
        let generation = generation
        isBuffering = true
        segments = []
        var segmentStarted = false
        var itemTime = time
        producer = Task { [weak self] in
            if seekFirst, let first = self?.lineup.first?.track { await first.seek(to: time) }
            while !Task.isCancelled {
                guard let self, self.generation == generation,
                      self.feedIndex < self.lineup.count, let track = self.lineup[self.feedIndex].track else { return }
                let rate = self.connectedFormat?.sampleRate ?? 44100
                let ahead = Double(self.scheduledEnd - self.playedSample) / rate

                if ahead > self.scheduleAhead {
                    // Warm up the next track once this one is decoded to its end.
                    if self.feedIndex == 0, self.lineup.count > 1, self.lineup[1].track == nil, await track.isFullyDecoded {
                        self.openNext()
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }

                switch await track.poll() {
                case .chunk(let chunk):
                    guard self.generation == generation else { return }
                    let format = chunk.buffer.format
                    if self.connectedFormat.map({ !Self.sameStream($0, format) }) ?? true {
                        // A new format: let what's scheduled play out, then reconnect.
                        await self.drain(generation: generation)
                        guard self.generation == generation else { return }
                        self.reconnect(format)
                    }
                    if !segmentStarted {
                        self.segments.append(Segment(nodeSample: self.scheduledEnd, itemID: track.id,
                                                     itemTime: itemTime, rate: format.sampleRate))
                        segmentStarted = true
                    }
                    self.node.scheduleBuffer(chunk.buffer, completionHandler: nil)
                    self.scheduledEnd += Int64(chunk.frames)
                    let enough = Double(self.scheduledEnd - self.playedSample) / format.sampleRate >= self.resumeAt
                    let complete = await track.isFullyDecoded
                    if self.isBuffering, enough || complete {
                        self.isBuffering = false
                        if self.isPlaying { self.startEngine(); self.node.play() }
                    }

                case .empty:
                    if !self.isBuffering, ahead < self.lowWater {
                        self.isBuffering = true
                        self.node.pause()
                    }
                    try? await Task.sleep(for: .milliseconds(30))

                case .ended:
                    guard self.feedIndex + 1 < self.lineup.count else {
                        self.allScheduled = true
                        if self.isBuffering {
                            self.isBuffering = false
                            if self.isPlaying { self.node.play() }
                        }
                        return
                    }
                    // Hand over: the next track follows on the node, sample for sample.
                    if self.lineup[1].track == nil { self.openNext() }
                    self.feedIndex += 1
                    segmentStarted = false
                    itemTime = 0

                case .failed(let error):
                    if self.feedIndex == 0 {
                        self.isBuffering = false
                        self.onFailure?(track.id, error)
                    } else {
                        // The next track failed while the current one still plays: let it
                        // finish, then report.
                        self.pendingFailure = (track.id, error)
                        self.allScheduled = true
                    }
                    return
                }
            }
        }
    }

    private func openNext() {
        guard lineup.count > 1, lineup[1].track == nil else { return }
        lineup[1].track = open(lineup[1].item)
    }

    /// Waits until everything scheduled has played.
    private func drain(generation: Int) async {
        while self.generation == generation, connectedFormat != nil, scheduledEnd > 0, playedSample < scheduledEnd {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func reconnect(_ format: AVAudioFormat) {
        node.stop()
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        connectedFormat = format
        // A stopped node counts from zero again; keep the track's place on the timeline.
        let shift = scheduledEnd
        segments = segments.compactMap { segment in
            segment.nodeSample >= shift ? Segment(nodeSample: segment.nodeSample - shift, itemID: segment.itemID,
                                                  itemTime: segment.itemTime, rate: segment.rate) : nil
        }
        scheduledEnd = 0
        lastPlayed = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setPreferredSampleRate(format.sampleRate)
        #endif
        if isPlaying {
            startEngine()
            node.play()
        }
    }

    private static func sameStream(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
        a.sampleRate == b.sampleRate && a.channelCount == b.channelCount
    }

    // MARK: Time

    /// Samples the node has played since it last started. A paused node reports no
    /// time at all, so the last known value stands in.
    private var playedSample: Int64 {
        if connectedFormat != nil, let nodeTime = node.lastRenderTime,
           nodeTime.isSampleTimeValid || nodeTime.isHostTimeValid,
           let playerTime = node.playerTime(forNodeTime: nodeTime) {
            lastPlayed = min(max(playerTime.sampleTime, 0), scheduledEnd)
        }
        return lastPlayed
    }

    private func segment(at sample: Int64) -> Segment? {
        guard !segments.isEmpty, scheduledEnd > 0 else { return nil }
        return segments.last { $0.nodeSample <= sample } ?? segments.first
    }

    /// Reports track changes and the end of the queue.
    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard isPlaying else { return }
        if let id = segment(at: playedSample)?.itemID, id != lastReportedItem {
            lastReportedItem = id
            // Earlier tracks are done: forget their segments and close them.
            if let index = segments.firstIndex(where: { $0.itemID == id }) { segments.removeFirst(index) }
            if let index = lineup.firstIndex(where: { $0.item.id == id }), index > 0 {
                for entry in lineup[..<index] { Self.close(entry.track) }
                lineup.removeFirst(index)
                feedIndex = max(0, feedIndex - index)
            }
            onAdvance?(id)
        }
        if allScheduled, scheduledEnd > 0, playedSample >= scheduledEnd {
            allScheduled = false
            heldTime = 0
            node.stop()
            if let (id, error) = pendingFailure {
                pendingFailure = nil
                onFailure?(id, error)
            } else {
                isPlaying = false
                onFinish?()
            }
        }
    }

    // MARK: Engine

    /// Pulls `frames` of output (offline rendering only).
    func renderOffline(_ frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames) else { return nil }
        let status = try engine.renderOffline(frames, to: buffer)
        return status == .success ? buffer : nil
    }

    /// Runs the track-change and end checks now (offline tests drive time themselves).
    func checkProgress() { tick() }

    private func startEngine() {
        guard !engine.isRunning else { return }
        if let offlineFormat, !engine.isInManualRenderingMode {
            try? engine.enableManualRenderingMode(.offline, format: offlineFormat, maximumFrameCount: 4096)
        }
        if connectedFormat == nil {
            engine.connect(node, to: engine.mainMixerNode, format: nil)
        }
        engine.prepare()
        try? engine.start()
    }

    /// Route or hardware change: the engine stopped and dropped its buffers.
    private func engineConfigurationChanged() {
        guard currentItemID != nil else { return }
        let time = currentTime
        connectedFormat = nil
        restartCurrent(at: time)
        if isPlaying { startEngine() }
    }
}
#endif
