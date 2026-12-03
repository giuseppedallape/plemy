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
        /// Seconds of overlap with the track before it; 0 plays them back to back.
        public var crossfade: TimeInterval
        public let open: @Sendable () async throws -> any AudioTrackSource

        public init(id: UUID, crossfade: TimeInterval = 0, open: @escaping @Sendable () async throws -> any AudioTrackSource) {
            self.id = id
            self.crossfade = crossfade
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
        /// Unique per entry: Repeat One lines up the same item twice.
        let serial: Int
        var track: BufferedTrack?
    }
    private var serials = 0
    private func entry(_ item: Item, track: BufferedTrack? = nil) -> Entry {
        serials += 1
        return Entry(item: item, serial: serials, track: track)
    }
    private var lineup: [Entry] = []
    /// Which entry of `lineup` is being scheduled on the node: 0, or 1 once the current
    /// track is all scheduled and the next one follows it.
    private var feedIndex = 0

    private struct Segment {
        var nodeSample: Int64
        var serial: Int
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
    private var lastReportedSerial = 0
    private var ignoreConfigurationChangesUntil = Date.distantPast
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
        lineup = [entry(item, track: open(item, at: time))]
        lastReportedSerial = lineup[0].serial
        if let next { lineup.append(entry(next)) }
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
        if let item { lineup.append(entry(item)) }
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
        lastReportedSerial = lineup[0].serial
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

                // Crossfade: once what's left of this track fits the overlap, mix it with
                // the start of the next one.
                if self.feedIndex + 1 < self.lineup.count, self.lineup[self.feedIndex + 1].item.crossfade > 0,
                   await track.isFullyDecoded {
                    let fade = self.lineup[self.feedIndex + 1].item.crossfade
                    if self.lineup[self.feedIndex + 1].track == nil { self.openNext() }
                    if await track.queuedDuration <= fade,
                       await self.crossfade(from: track, generation: generation) {
                        segmentStarted = true
                        continue
                    }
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
                        self.segments.append(Segment(nodeSample: self.scheduledEnd, serial: self.lineup[self.feedIndex].serial,
                                                     itemID: track.id, itemTime: itemTime, rate: format.sampleRate))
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
        let index = feedIndex + 1
        guard index < lineup.count, lineup[index].track == nil else { return }
        lineup[index].track = open(lineup[index].item)
    }

    /// Frames mixed by the last crossfade (tests).
    private(set) var lastCrossfadeFrames = 0

    /// Mixes the rest of `track` with the start of the next track and schedules it;
    /// the next track becomes the one being fed. `false` when it can't happen (the next
    /// track isn't ready in time, failed, or has another format): the current track is
    /// then left as it was, to end normally.
    private func crossfade(from track: BufferedTrack, generation: Int) async -> Bool {
        let nextIndex = feedIndex + 1
        guard nextIndex < lineup.count, let next = lineup[nextIndex].track else { return false }

        // Everything left of the current track.
        var tail: [PCMChunk] = []
        while case .chunk(let chunk) = await track.poll() { tail.append(chunk) }
        let tailFrames = tail.reduce(0) { $0 + $1.frames }
        guard let format = tail.first?.buffer.format, tailFrames > 0 else {
            await track.pushBack(tail)
            return false
        }

        // As much of the next track, while what's scheduled still plays.
        var head: [PCMChunk] = []
        var headFrames = 0
        var giveUp = false
        var nextEnded = false
        while headFrames < tailFrames, !giveUp, !nextEnded {
            guard self.generation == generation else { return false }
            switch await next.poll() {
            case .chunk(let chunk): head.append(chunk); headFrames += chunk.frames
            case .ended: nextEnded = true; giveUp = headFrames == 0
            case .failed: giveUp = true
            case .empty:
                let ahead = Double(scheduledEnd - playedSample) / format.sampleRate
                if ahead < lowWater + 0.2 { giveUp = true } else { try? await Task.sleep(for: .milliseconds(20)) }
            }
        }
        let sameFormat = head.allSatisfy { Self.sameStream($0.buffer.format, format) }
        let frames = min(tailFrames, headFrames)
        guard !giveUp, sameFormat, headFrames > 0, self.generation == generation,
              let mixed = Self.mix(tail: tail, head: head, frames: frames, format: format) else {
            await next.pushBack(head)
            await track.pushBack(tail)
            return false
        }

        // The next track starts where the mix starts (after any unmixed bit of the tail).
        let mixStart = scheduledEnd + Int64(tailFrames - frames)
        segments.append(Segment(nodeSample: mixStart, serial: lineup[nextIndex].serial, itemID: next.id,
                                itemTime: 0, rate: format.sampleRate))
        for buffer in [mixed.overlap, mixed.rest].compactMap({ $0 }) {
            node.scheduleBuffer(buffer, completionHandler: nil)
            scheduledEnd += Int64(buffer.frameLength)
        }
        lastCrossfadeFrames = frames
        feedIndex = nextIndex
        return true
    }

    /// Equal-power crossfade of the end of one track into the start of the next.
    /// `rest` is what's left of either side after the overlap.
    static func mix(tail: [PCMChunk], head: [PCMChunk], frames: Int, format: AVAudioFormat)
        -> (overlap: AVAudioPCMBuffer, rest: AVAudioPCMBuffer?)? {
        guard let a = concat(tail, format: format), let b = concat(head, format: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        out.frameLength = AVAudioFrameCount(frames)
        let aStart = Int(a.frameLength) - frames
        for channel in 0..<Int(format.channelCount) {
            let src = a.floatChannelData![channel], dst = b.floatChannelData![channel], o = out.floatChannelData![channel]
            for i in 0..<frames {
                let t = (Float(i) + 0.5) / Float(frames)
                o[i] = src[aStart + i] * cos(t * .pi / 2) + dst[i] * sin(t * .pi / 2)
            }
        }
        // A longer tail than head (a very short next track) isn't mixed: play it first.
        var rest: AVAudioPCMBuffer?
        let leftover = Int(b.frameLength) - frames
        if leftover > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(leftover)) {
            buffer.frameLength = AVAudioFrameCount(leftover)
            for channel in 0..<Int(format.channelCount) {
                buffer.floatChannelData![channel].update(from: b.floatChannelData![channel] + frames, count: leftover)
            }
            rest = buffer
        }
        if aStart > 0, let before = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(aStart + frames)) {
            // Prepend the unmixed part of the tail to the overlap.
            before.frameLength = AVAudioFrameCount(aStart + frames)
            for channel in 0..<Int(format.channelCount) {
                before.floatChannelData![channel].update(from: a.floatChannelData![channel], count: aStart)
                (before.floatChannelData![channel] + aStart).update(from: out.floatChannelData![channel], count: frames)
            }
            return (before, rest)
        }
        return (out, rest)
    }

    static func concat(_ chunks: [PCMChunk], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let total = chunks.reduce(0) { $0 + $1.frames }
        guard total > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)) else { return nil }
        var offset = 0
        for chunk in chunks {
            for channel in 0..<Int(format.channelCount) {
                (out.floatChannelData![channel] + offset).update(from: chunk.buffer.floatChannelData![channel], count: chunk.frames)
            }
            offset += chunk.frames
        }
        out.frameLength = AVAudioFrameCount(total)
        return out
    }

    /// Waits until everything scheduled has played.
    private func drain(generation: Int) async {
        while self.generation == generation, connectedFormat != nil, scheduledEnd > 0, playedSample < scheduledEnd {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// What the node plays: the decoded track's format.
    public var outputFormat: AVAudioFormat? { connectedFormat }
    /// The hardware's rate (what reaches the speakers or the DAC).
    public var hardwareSampleRate: Double { engine.outputNode.outputFormat(forBus: 0).sampleRate }

    private func reconnect(_ format: AVAudioFormat) {
        #if os(iOS)
        // Ask the hardware for the track's rate before (re)starting, so nothing gets
        // resampled where the route allows it (USB DACs, wired). Bluetooth and AirPlay
        // keep their own rate.
        let session = AVAudioSession.sharedInstance()
        if session.sampleRate != format.sampleRate {
            ignoreConfigurationChangesUntil = .now + 1.5
            engine.stop()
            try? session.setPreferredSampleRate(format.sampleRate)
        }
        #endif
        node.stop()
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        connectedFormat = format
        // A stopped node counts from zero again; keep the track's place on the timeline.
        let shift = scheduledEnd
        segments = segments.compactMap { segment in
            segment.nodeSample >= shift ? Segment(nodeSample: segment.nodeSample - shift, serial: segment.serial,
                                                  itemID: segment.itemID, itemTime: segment.itemTime, rate: segment.rate) : nil
        }
        scheduledEnd = 0
        lastPlayed = 0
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
        if let playing = segment(at: playedSample), playing.serial != lastReportedSerial {
            let id = playing.itemID
            lastReportedSerial = playing.serial
            lastReportedItem = id
            // Earlier tracks are done: forget their segments and close them.
            if let index = segments.firstIndex(where: { $0.serial == playing.serial }) { segments.removeFirst(index) }
            if let index = lineup.firstIndex(where: { $0.serial == playing.serial }), index > 0 {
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
        // Our own sample rate change: the engine is restarted right after anyway.
        if Date.now < ignoreConfigurationChangesUntil {
            if isPlaying, !engine.isRunning { startEngine(); node.play() }
            return
        }
        guard currentItemID != nil else { return }
        let time = currentTime
        connectedFormat = nil
        restartCurrent(at: time)
        if isPlaying { startEngine() }
    }
}
#endif
