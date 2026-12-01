import AVFoundation
import Foundation
import Testing
@testable import PlexKit

/// Decodes FLAC files written by the system encoder and compares every sample with what
/// `AVAudioFile` decodes from the same file.
@Suite(.serialized) struct FLACTests {

    /// 12 s of noisy sweep, so frames vary in size. Written once per configuration.
    static func makeFile(rate: Double, bits: Int, channels: Int = 2, variant: Int = 0) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "plemy-test-\(Int(rate))-\(bits)-\(channels)-\(variant).flac")
        if FileManager.default.fileExists(atPath: url.path()) { return url }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                   channels: AVAudioChannelCount(channels), interleaved: false)!
        let frames = AVAudioFrameCount(rate * 12)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        var seed: UInt64 = 42 &+ UInt64(variant)
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let noise = Float(Int64(bitPattern: seed) >> 40) / Float(1 << 23) * 0.05
            let value = Float(0.4 * sin(2 * .pi * (200 + 40 * Double(variant + 1) * t) * t)) + noise
            for channel in 0..<channels { buffer.floatChannelData![channel][i] = channel == 0 ? value : -value * 0.5 }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: rate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitDepthHintKey: bits,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
        return url
    }

    /// Ground truth, from the system's file reader.
    static func reference(_ url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return buffer
    }

    static let configurations: [(Double, Int)] = [(44100, 16), (96000, 24), (192000, 24)]

    @Test(arguments: configurations)
    func readsMetadata(rate: Double, bits: Int) async throws {
        let url = try Self.makeFile(rate: rate, bits: bits)
        let reference = try Self.reference(url)
        let metadata = try await FLAC.readMetadata(from: try FileByteSource(url: url))
        #expect(metadata.streamInfo.sampleRate == Int(rate))
        #expect(metadata.streamInfo.channels == 2)
        #expect(metadata.streamInfo.totalSamples == Int64(reference.frameLength))
    }

    @Test(arguments: configurations)
    func decodesEverySample(rate: Double, bits: Int) async throws {
        let url = try Self.makeFile(rate: rate, bits: bits)
        let reference = try Self.reference(url)
        let reader = try await FLACReader.open(try FileByteSource(url: url))
        let decoder = try FLACDecoder(streamInfo: await reader.streamInfo)

        var position = 0
        while let frames = try await reader.read(minSamples: 20_000) {
            #expect(frames.firstSample == Int64(position))
            let pcm = try #require(try decoder.decode(frames))
            #expect(Int(pcm.frameLength) == frames.sampleCount)
            try Self.expectSame(pcm, reference, at: position)
            position += Int(pcm.frameLength)
        }
        #expect(position == Int(reference.frameLength))
    }

    @Test(arguments: configurations)
    func seeksToExactSamples(rate: Double, bits: Int) async throws {
        let url = try Self.makeFile(rate: rate, bits: bits)
        let reference = try Self.reference(url)
        let total = Int(reference.frameLength)
        let reader = try await FLACReader.open(try FileByteSource(url: url))
        let decoder = try FLACDecoder(streamInfo: await reader.streamInfo)

        // Ends, middle, near the end, and backwards jumps.
        let targets = [total - 10, 0, total / 2, 1, total - 5000, 12345, total / 3 + 7, total * 9 / 10]
        for target in targets {
            let frameStart = try await reader.seek(toSample: Int64(target))
            #expect(frameStart <= Int64(target))
            decoder.reset()
            let frames = try #require(try await reader.read(minSamples: 1))
            #expect(frames.firstSample == frameStart)
            let pcm = try #require(try decoder.decode(frames, skip: target - Int(frameStart)))
            try Self.expectSame(pcm, reference, at: target)
        }
    }

    @Test func seeksWithFewReads() async throws {
        let url = try Self.makeFile(rate: 192000, bits: 24)
        let counting = CountingSource(try FileByteSource(url: url))
        let reader = try await FLACReader.open(counting)
        let before = counting.reads
        try await reader.seek(toSample: 192000 * 10)
        // Bisection: a handful of reads, not a walk through the file.
        #expect(counting.reads - before < 40)
    }

    static func expectSame(_ pcm: AVAudioPCMBuffer, _ reference: AVAudioPCMBuffer, at position: Int,
                           sourceLocation: SourceLocation = #_sourceLocation) throws {
        let count = min(Int(pcm.frameLength), Int(reference.frameLength) - position)
        for channel in 0..<Int(pcm.format.channelCount) {
            let decoded = pcm.floatChannelData![channel]
            let expected = reference.floatChannelData![channel] + position
            var mismatch: Int?
            for i in 0..<count where decoded[i] != expected[i] {
                mismatch = i
                break
            }
            #expect(mismatch == nil, "channel \(channel) differs at \(position + (mismatch ?? 0))", sourceLocation: sourceLocation)
        }
    }
}

/// Counts reads, to check seeking stays cheap.
final class CountingSource: ByteSource, @unchecked Sendable {
    private let base: ByteSource
    private let lock = NSLock()
    private var count = 0
    var reads: Int { lock.withLock { count } }

    init(_ base: ByteSource) { self.base = base }

    func length() async throws -> Int64 { try await base.length() }

    func read(_ range: Range<Int64>) async throws -> Data {
        lock.withLock { count += 1 }
        return try await base.read(range)
    }
}
