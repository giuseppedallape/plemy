import Foundation

/// Walks the frames of a FLAC file and jumps to any sample, reading only what it needs.
///
/// **Frames.** A frame ends where the next valid header starts, and "valid" is strict:
/// the header's CRC-8 checks, it continues the sample count, and the CRC-16 of the frame
/// before it checks. A stray sync pattern inside audio data can't pass all three.
///
/// **Seeking** narrows a byte range around the target: from the seek table when there
/// is one, then by interpolating, syncing to the next real frame and reading its sample
/// number. A few small reads, wherever the target is, instead of the whole way there.
public actor FLACReader {
    /// Contiguous frames, ready for the decoder.
    public struct Frames: Sendable {
        public var data: Data
        public var packets: [Packet]
        /// First sample of the first frame.
        public var firstSample: Int64
        public var sampleCount: Int { packets.reduce(0) { $0 + $1.samples } }
    }

    public struct Packet: Sendable, Equatable {
        public var offset: Int
        public var size: Int
        public var samples: Int
    }

    public enum ReadError: Error {
        case lostSync
    }

    public let metadata: FLAC.Metadata
    public var streamInfo: FLAC.StreamInfo { metadata.streamInfo }

    private let source: ByteSource
    private let fileLength: Int64
    /// Where the next frame starts, and its first sample.
    private var position: Int64
    private var nextSample: Int64 = 0
    /// Bytes read ahead of `position`.
    private var window = Data()
    private var windowStart: Int64 = 0

    private var probeSize: Int64 { max(Int64(metadata.streamInfo.maxFrameSize) * 2, 64 * 1024) }
    /// Longest a frame may be before we give up looking for its end.
    private var frameLimit: Int64 { max(Int64(metadata.streamInfo.maxFrameSize) * 2, 1024 * 1024) }

    public static func open(_ source: ByteSource) async throws -> FLACReader {
        let metadata = try await FLAC.readMetadata(from: source)
        let length = try await source.length()
        return FLACReader(source: source, metadata: metadata, length: length)
    }

    private init(source: ByteSource, metadata: FLAC.Metadata, length: Int64) {
        self.source = source
        self.metadata = metadata
        self.fileLength = length
        self.position = metadata.audioOffset
    }

    // MARK: Reading

    /// The next frames, at least `minSamples` worth unless the stream ends; `nil` at the end.
    public func read(minSamples: Int) async throws -> Frames? {
        var frames = Frames(data: Data(), packets: [], firstSample: nextSample)
        while frames.sampleCount < minSamples {
            guard let (header, end) = try await frame(at: position) else { break }
            let bytes = try await bytes(position..<end)
            frames.packets.append(Packet(offset: frames.data.count, size: bytes.count, samples: header.blockSize))
            frames.data.append(bytes)
            position = end
            nextSample = header.firstSample + Int64(header.blockSize)
        }
        dropWindow(before: position)
        prefetch()
        return frames.packets.isEmpty ? nil : frames
    }

    // MARK: Seeking

    /// Moves to the frame holding `sample` and returns that frame's first sample: the
    /// decoder drops the difference to land exactly.
    @discardableResult
    public func seek(toSample target: Int64) async throws -> Int64 {
        let info = metadata.streamInfo
        let target = max(0, info.totalSamples > 0 ? min(target, info.totalSamples - 1) : target)

        // Known frame starts below and above the target.
        var low = (offset: metadata.audioOffset, sample: Int64(0))
        var high = (offset: fileLength, sample: info.totalSamples > 0 ? info.totalSamples : Int64.max)
        for point in metadata.seekTable {
            let offset = metadata.audioOffset + point.offset
            guard offset < fileLength else { continue }
            if point.sample <= target, point.sample >= low.sample { low = (offset, point.sample) }
            if point.sample > target, point.sample < high.sample { high = (offset, point.sample) }
        }

        // Bisect (by interpolation) while the range is more than a few frames wide.
        var probes = 0
        while high.offset - low.offset > probeSize * 2, high.sample != .max, probes < 24 {
            probes += 1
            let fraction = Double(target - low.sample) / Double(high.sample - low.sample)
            // Aim a little early: syncing moves forward to the next frame.
            var guess = low.offset + Int64(fraction * Double(high.offset - low.offset)) - Int64(info.maxFrameSize)
            guess = min(max(guess, low.offset + 1), high.offset - probeSize)
            guard let (offset, header, end) = try await sync(from: guess, before: high.offset, samples: low.sample..<high.sample) else {
                break
            }
            if header.firstSample > target {
                high = (offset, header.firstSample)
            } else if target < header.firstSample + Int64(header.blockSize) {
                low = (offset, header.firstSample)
                break
            } else {
                low = (end, header.firstSample + Int64(header.blockSize))
            }
        }

        // Walk the last stretch frame by frame.
        position = low.offset
        nextSample = low.sample
        dropWindow(before: position)
        while let (header, end) = try await frame(at: position),
              header.firstSample + Int64(header.blockSize) <= target {
            position = end
            nextSample = header.firstSample + Int64(header.blockSize)
        }
        dropWindow(before: position)
        prefetch()
        return nextSample
    }

    /// The first real frame at or after `offset`.
    private func sync(from offset: Int64, before limit: Int64, samples: Range<Int64>) async throws -> (Int64, FLAC.FrameHeader, Int64)? {
        var start = offset
        while start < limit {
            let chunkEnd = min(start + probeSize, limit)
            let data = try await bytes(start..<min(chunkEnd + 32, fileLength))
            var found: (Int, FLAC.FrameHeader)?
            data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                var i = 0
                while i < Int(chunkEnd - start) {
                    if bytes[i] == 0xFF,
                       let header = FLAC.frameHeader(in: bytes, at: i, streamInfo: metadata.streamInfo),
                       samples.contains(header.firstSample) {
                        found = (i, header)
                        return
                    }
                    i += 1
                }
            }
            guard let (index, _) = found else {
                start = chunkEnd
                continue
            }
            let candidate = start + Int64(index)
            // Only a frame whose end checks out is real.
            if let (header, end) = try await frame(at: candidate) {
                return (candidate, header, end)
            }
            start = candidate + 1
        }
        return nil
    }

    // MARK: Frames

    /// The frame starting at `offset` and where it ends; `nil` at the end of the stream
    /// or when there's no valid frame there.
    private func frame(at offset: Int64) async throws -> (FLAC.FrameHeader, Int64)? {
        guard offset < fileLength else { return nil }
        let info = metadata.streamInfo
        if info.totalSamples > 0, nextSample >= info.totalSamples, offset == position { return nil }

        let head = try await bytes(offset..<min(offset + 32, fileLength))
        let header: FLAC.FrameHeader? = head.withUnsafeBytes {
            FLAC.frameHeader(in: $0.bindMemory(to: UInt8.self), at: 0, streamInfo: info)
        }
        guard let header else { return nil }
        let expectedNext = header.firstSample + Int64(header.blockSize)
        let isLast = info.totalSamples > 0 && expectedNext >= info.totalSamples

        var crc: UInt16 = 0
        var scanned = offset
        var readEnd = offset
        let minLength = Int64(max(info.minFrameSize, header.headerLength + 2))
        while true {
            if readEnd >= fileLength {
                // The last frame runs to the end of the file.
                return crc == 0 || isLast ? (header, fileLength) : nil
            }
            guard readEnd - offset < frameLimit else { return nil }
            let chunkEnd = min(readEnd + 64 * 1024, fileLength)
            // A little extra past the chunk so a header straddling the edge can be read.
            let data = try await bytes(readEnd..<min(chunkEnd + 32, fileLength))
            var end: Int64?
            data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                let count = Int(chunkEnd - readEnd)
                for i in 0..<count {
                    let at = readEnd + Int64(i)
                    if at - offset >= minLength, crc == 0 {
                        if bytes[i] == 0xFF,
                           let next = FLAC.frameHeader(in: bytes, at: i, streamInfo: info),
                           next.firstSample == expectedNext {
                            end = at
                            return
                        }
                        if isLast, Self.isTrailer(bytes, at: i) {
                            end = at
                            return
                        }
                    }
                    crc = FLAC.crc16(crc, bytes[i])
                }
            }
            if let end { return (header, end) }
            scanned = chunkEnd
            readEnd = scanned
        }
    }

    /// Tags some files carry after the audio.
    private static func isTrailer(_ bytes: UnsafeBufferPointer<UInt8>, at i: Int) -> Bool {
        guard i + 3 <= bytes.count else { return false }
        let a = bytes[i], b = bytes[i + 1], c = bytes[i + 2]
        return (a == 0x54 && b == 0x41 && c == 0x47) // TAG
            || (a == 0x49 && b == 0x44 && c == 0x33) // ID3
            || (a == 0x41 && b == 0x50 && c == 0x45) // APE
    }

    // MARK: Bytes

    /// Bytes from the read-ahead window, extending it as needed.
    private func bytes(_ range: Range<Int64>) async throws -> Data {
        let windowEnd = windowStart + Int64(window.count)
        if range.lowerBound >= windowStart, range.upperBound <= windowEnd {
            let from = Int(range.lowerBound - windowStart), to = Int(range.upperBound - windowStart)
            return window.subdata(in: from..<to)
        }
        if range.lowerBound >= windowStart, range.lowerBound <= windowEnd, window.count < 8 * 1024 * 1024 {
            // Contiguous with the window: grow it.
            let more = try await source.read(windowEnd..<max(range.upperBound, windowEnd + 128 * 1024))
            window.append(more)
        } else {
            windowStart = range.lowerBound
            window = try await source.read(range.lowerBound..<max(range.upperBound, range.lowerBound + 128 * 1024))
        }
        let from = Int(range.lowerBound - windowStart)
        let to = min(Int(range.upperBound - windowStart), window.count)
        return from < to ? window.subdata(in: from..<to) : Data()
    }

    private func dropWindow(before offset: Int64) {
        guard offset > windowStart else { return }
        let drop = Int(min(offset - windowStart, Int64(window.count)))
        guard drop > 256 * 1024 || drop == window.count else { return }
        window.removeFirst(drop)
        window = Data(window)
        windowStart += Int64(drop)
    }

    private func prefetch() {
        guard let http = source as? HTTPByteSource else { return }
        let from = position
        Task { await http.prefetch(from..<from + 2 * HTTPByteSource.chunkSize) }
    }
}
