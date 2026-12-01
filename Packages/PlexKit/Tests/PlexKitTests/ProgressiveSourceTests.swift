import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import PlexKit

/// Decodes an AAC stream (ADTS, like a transcode) fed in chunks.
@Suite struct ProgressiveSourceTests {
    @Test func decodesAStreamFedInChunks() async throws {
        let flac = try FLACTests.makeFile(rate: 44100, bits: 16, variant: 3)
        let reference = try FLACTests.reference(flac)
        let aac = FileManager.default.temporaryDirectory.appending(path: "plemy-test-stream.aac")
        try? FileManager.default.removeItem(at: aac)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = ["-f", "adts", "-d", "aac", "-b", "256000", flac.path(), aac.path()]
        try process.run()
        process.waitUntilExit()
        let bytes = try Data(contentsOf: aac)

        let source = ProgressiveTrackSource(fileType: kAudioFileAAC_ADTSType) { _ in
            AsyncThrowingStream { continuation in
                var offset = 0
                while offset < bytes.count {
                    continuation.yield(bytes.subdata(in: offset..<min(offset + 7000, bytes.count)))
                    offset += 7000
                }
                continuation.finish()
            }
        }
        let format = await source.format
        #expect(format.sampleRate == 44100)
        #expect(format.channelCount == 2)

        var frames = 0
        var energy = 0.0
        while let chunk = try await source.next() {
            frames += chunk.frames
            for i in 0..<chunk.frames { energy += Double(chunk.buffer.floatChannelData![0][i] * chunk.buffer.floatChannelData![0][i]) }
        }
        var referenceEnergy = 0.0
        for i in 0..<Int(reference.frameLength) { referenceEnergy += Double(reference.floatChannelData![0][i] * reference.floatChannelData![0][i]) }
        // Lossy: same length (give or take encoder padding) and loudness.
        #expect(abs(frames - Int(reference.frameLength)) < 4096)
        #expect(abs(energy / referenceEnergy - 1) < 0.05)
    }
}
