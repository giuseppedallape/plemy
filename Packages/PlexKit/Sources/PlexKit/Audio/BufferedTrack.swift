#if !os(watchOS)
import AVFoundation

/// Opens a track and decodes ahead of playback, so the network has slack and the next
/// track is ready before the current one ends.
actor BufferedTrack {
    enum Poll {
        case chunk(PCMChunk)
        /// Nothing decoded yet: still opening, or the network is behind.
        case empty
        case ended
        case failed(Error)
    }

    nonisolated let id: UUID
    private let open: @Sendable () async throws -> any AudioTrackSource
    private let aheadLimit: TimeInterval

    private var source: (any AudioTrackSource)?
    private var queue: [PCMChunk] = []
    private var queued: TimeInterval = 0
    private var decodedToEnd = false
    private var failure: Error?
    private var fill: Task<Void, Never>?
    /// Bumped by each seek, so a fill started before it drops what it decoded.
    private var epoch = 0
    private(set) var format: AVAudioFormat?

    init(id: UUID, aheadLimit: TimeInterval = 15, open: @escaping @Sendable () async throws -> any AudioTrackSource) {
        self.id = id
        self.aheadLimit = aheadLimit
        self.open = open
    }

    /// Opens the track and starts decoding from `time`.
    func start(at time: TimeInterval = 0) {
        guard fill == nil else { return }
        restart(at: time)
    }

    func seek(to time: TimeInterval) {
        restart(at: time)
    }

    func cancel() {
        fill?.cancel()
        fill = nil
        queue = []
        queued = 0
    }

    /// Whether everything is decoded (time to warm up the next track).
    var isFullyDecoded: Bool { decodedToEnd }
    /// Audio decoded and not yet taken.
    var queuedDuration: TimeInterval { queued }

    /// Puts chunks back in front, in order (a crossfade that couldn't happen).
    func pushBack(_ chunks: [PCMChunk]) {
        queue.insert(contentsOf: chunks, at: 0)
        queued += chunks.reduce(0) { $0 + $1.duration }
    }
    var isStarted: Bool { fill != nil }

    func poll() -> Poll {
        if !queue.isEmpty {
            let chunk = queue.removeFirst()
            queued -= chunk.duration
            return .chunk(chunk)
        }
        if let failure { return .failed(failure) }
        return decodedToEnd ? .ended : .empty
    }

    private func restart(at time: TimeInterval) {
        // The old fill may be inside the source: let it stop before touching it again.
        let previous = fill
        previous?.cancel()
        epoch += 1
        queue = []
        queued = 0
        decodedToEnd = false
        failure = nil
        let epoch = epoch
        fill = Task {
            await previous?.value
            await self.run(from: time, epoch: epoch)
        }
    }

    private func run(from time: TimeInterval, epoch: Int) async {
        do {
            let source: any AudioTrackSource
            if let existing = self.source {
                source = existing
            } else {
                source = try await open()
                guard epoch == self.epoch else { return }
                self.source = source
                format = await source.format
            }
            guard epoch == self.epoch, !Task.isCancelled else { return }
            if time > 0 || epoch > 1 { try await source.seek(to: time) }
            while !Task.isCancelled, epoch == self.epoch {
                if queued >= aheadLimit {
                    try await Task.sleep(for: .milliseconds(100))
                    continue
                }
                guard let chunk = try await source.next() else {
                    if epoch == self.epoch { decodedToEnd = true }
                    return
                }
                guard epoch == self.epoch else { return }
                queue.append(chunk)
                queued += chunk.duration
            }
        } catch is CancellationError {
        } catch {
            if epoch == self.epoch { failure = error }
        }
    }
}
#endif
