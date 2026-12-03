#if !os(watchOS)
import AVFoundation

/// Decoded audio for one track, with exact seeking.
public protocol AudioTrackSource: AnyObject, Sendable {
    /// Float PCM, non-interleaved: what every buffer comes in.
    var format: AVAudioFormat { get async }
    /// Moves so the next buffer starts exactly at `seconds`.
    func seek(to seconds: TimeInterval) async throws
    /// The next stretch of audio; `nil` at the end.
    func next() async throws -> PCMChunk?
}

/// A PCM buffer handed between tasks. Each one is filled once and then only read.
public struct PCMChunk: @unchecked Sendable {
    public let buffer: AVAudioPCMBuffer
    public var frames: Int { Int(buffer.frameLength) }
    public var duration: TimeInterval { Double(buffer.frameLength) / buffer.format.sampleRate }
}

// MARK: - FLAC

/// A FLAC file, streamed or on disk.
public actor FLACTrackSource: AudioTrackSource {
    private let reader: FLACReader
    private let decoder: FLACDecoder
    private let rate: Double
    /// Samples to drop from the next decoded frames after a seek.
    private var skip = 0

    public init(_ source: ByteSource) async throws {
        reader = try await FLACReader.open(source)
        let info = await reader.streamInfo
        decoder = try FLACDecoder(streamInfo: info)
        rate = Double(info.sampleRate)
    }

    public var format: AVAudioFormat { decoder.outputFormat }

    public func seek(to seconds: TimeInterval) async throws {
        let target = Int64((max(seconds, 0) * rate).rounded())
        let frameStart = try await reader.seek(toSample: target)
        skip = Int(target - frameStart)
        decoder.reset()
    }

    public func next() async throws -> PCMChunk? {
        // About half a second per buffer.
        while let frames = try await reader.read(minSamples: Int(rate / 2)) {
            let toSkip = skip
            skip = max(0, skip - frames.sampleCount)
            if let pcm = try decoder.decode(frames, skip: toSkip) { return PCMChunk(buffer: pcm) }
        }
        return nil
    }
}

// MARK: - File

/// Any file the system can read (downloads in AAC, MP3, ALAC…).
public actor FileTrackSource: AudioTrackSource {
    private let file: AVAudioFile

    public init(url: URL) throws {
        file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    public var format: AVAudioFormat { file.processingFormat }

    public func seek(to seconds: TimeInterval) async throws {
        let frame = AVAudioFramePosition((max(seconds, 0) * file.processingFormat.sampleRate).rounded())
        file.framePosition = min(frame, file.length)
    }

    public func next() async throws -> PCMChunk? {
        let count = AVAudioFrameCount(file.processingFormat.sampleRate / 2)
        guard file.framePosition < file.length,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return nil }
        try file.read(into: buffer, frameCount: count)
        return buffer.frameLength > 0 ? PCMChunk(buffer: buffer) : nil
    }
}
#endif

#if !os(watchOS)
import Accelerate

/// Another source with a fixed gain, for volume normalization.
public actor GainedSource: AudioTrackSource {
    private let base: any AudioTrackSource
    public nonisolated let gain: Float

    public init(_ base: any AudioTrackSource, gain: Float) {
        self.base = base
        self.gain = gain
    }

    public var format: AVAudioFormat { get async { await base.format } }

    public func seek(to seconds: TimeInterval) async throws {
        try await base.seek(to: seconds)
    }

    public func next() async throws -> PCMChunk? {
        guard let chunk = try await base.next() else { return nil }
        if gain != 1, let channels = chunk.buffer.floatChannelData {
            var gain = gain
            for channel in 0..<Int(chunk.buffer.format.channelCount) {
                vDSP_vsmul(channels[channel], 1, &gain, channels[channel], 1, vDSP_Length(chunk.frames))
            }
        }
        return chunk
    }
}
#endif
