import AVFoundation
import Foundation
import Testing
@testable import PlexKit

/// Drives the engine offline and checks its output sample by sample.
@MainActor
@Suite(.serialized) struct AudioEngineTests {
    let rate = 44100.0

    func file(_ variant: Int) throws -> URL { try FLACTests.makeFile(rate: rate, bits: 16, variant: variant) }

    func item(_ url: URL) -> AudioEnginePlayer.Item {
        AudioEnginePlayer.Item(id: UUID()) { try await FLACTrackSource(FileByteSource(url: url)) }
    }

    func makePlayer() -> AudioEnginePlayer {
        AudioEnginePlayer(offlineFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!)
    }

    /// Renders `seconds` of output, letting the engine buffer before each slice.
    func render(_ player: AudioEnginePlayer, seconds: Double, into output: inout [[Float]]) async throws {
        var remaining = Int(seconds * rate)
        while remaining > 0 {
            var waited = 0
            while player.isBuffering, waited < 500 {
                try await Task.sleep(for: .milliseconds(5))
                waited += 1
            }
            // Give the producer a turn to top up.
            try await Task.sleep(for: .milliseconds(2))
            let count = min(remaining, 2048)
            let buffer = try #require(try player.renderOffline(AVAudioFrameCount(count)))
            for channel in 0..<2 {
                output[channel].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength)))
            }
            remaining -= Int(buffer.frameLength)
            player.checkProgress()
        }
    }

    @Test func playsTracksBackToBackWithoutAGap() async throws {
        let a = try file(1), b = try file(2)
        let refA = try FLACTests.reference(a), refB = try FLACTests.reference(b)
        let player = makePlayer()
        let first = item(a), second = item(b)
        var advanced: [UUID] = []
        var finished = false
        player.onAdvance = { advanced.append($0) }
        player.onFinish = { finished = true }
        player.load(first, next: second)
        player.play()

        var output: [[Float]] = [[], []]
        let total = Double(refA.frameLength + refB.frameLength) / rate
        try await render(player, seconds: total + 0.5, into: &output)

        #expect(advanced == [second.id])
        #expect(finished)
        // A, then B straight after: not one sample of silence or overlap between them.
        let lengthA = Int(refA.frameLength)
        for channel in 0..<2 {
            let a = Array(UnsafeBufferPointer(start: refA.floatChannelData![channel], count: lengthA))
            let b = Array(UnsafeBufferPointer(start: refB.floatChannelData![channel], count: Int(refB.frameLength)))
            #expect(Array(output[channel][0..<lengthA]) == a)
            #expect(Array(output[channel][lengthA..<lengthA + b.count]) == b)
        }
    }

    @Test func seeksToTheExactSample() async throws {
        let a = try file(1)
        let ref = try FLACTests.reference(a)
        let player = makePlayer()
        player.load(item(a))
        player.play()
        var output: [[Float]] = [[], []]
        try await render(player, seconds: 1, into: &output)

        player.seek(to: 7.25)
        #expect(abs(player.currentTime - 7.25) < 0.001)
        var after: [[Float]] = [[], []]
        try await render(player, seconds: 0.5, into: &after)
        let start = Int(7.25 * rate)
        let expected = Array(UnsafeBufferPointer(start: ref.floatChannelData![0] + start, count: after[0].count))
        #expect(after[0] == expected)
        #expect(abs(player.currentTime - 7.75) < 0.05)
    }

    /// A seek right after the track was decoded to its end must not hand over to the
    /// next track, nor play a moment of audio from before the seek.
    @Test func seekAfterDecodingToTheEndStaysOnTheTrack() async throws {
        let a = try file(1), b = try file(2)
        let ref = try FLACTests.reference(a)
        let player = makePlayer()
        var advanced: [UUID] = []
        player.onAdvance = { advanced.append($0) }
        player.load(item(a), next: item(b))
        player.play()
        var output: [[Float]] = [[], []]
        try await render(player, seconds: 0.2, into: &output)

        // Near the end: the rest decodes completely.
        player.seek(to: 11)
        try await render(player, seconds: 0.3, into: &output)
        try await Task.sleep(for: .milliseconds(200))

        player.seek(to: 3)
        var after: [[Float]] = [[], []]
        try await render(player, seconds: 0.5, into: &after)
        let start = Int(3 * rate)
        let expected = Array(UnsafeBufferPointer(start: ref.floatChannelData![0] + start, count: after[0].count))
        #expect(after[0] == expected)
        #expect(advanced.isEmpty)
        #expect(abs(player.currentTime - 3.5) < 0.05)
    }
}
