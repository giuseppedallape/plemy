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

    /// With a crossfade the end of A and the start of B overlap, equal-power, and the
    /// rest of each plays untouched.
    @Test func crossfadesIntoTheNextTrack() async throws {
        let a = try file(1), b = try file(2)
        let refA = try FLACTests.reference(a), refB = try FLACTests.reference(b)
        let player = makePlayer()
        let second = AudioEnginePlayer.Item(id: UUID(), crossfade: 3) { try await FLACTrackSource(FileByteSource(url: b)) }
        var advanced: [UUID] = []
        var finished = false
        player.onAdvance = { advanced.append($0) }
        player.onFinish = { finished = true }
        player.load(item(a), next: second)
        player.play()
        // Offline rendering runs far faster than real time: let decoding get ahead, as it
        // is in real playback, so the fade has its full length to work with.
        try await Task.sleep(for: .milliseconds(500))

        var output: [[Float]] = [[], []]
        let total = Double(refA.frameLength + refB.frameLength) / rate
        try await render(player, seconds: total, into: &output)

        #expect(advanced == [second.id])
        #expect(finished)
        let overlap = player.lastCrossfadeFrames
        // Between 2.5 and 3 s: what was left to schedule when the fade began.
        #expect(overlap > Int(2.4 * rate) && overlap <= Int(3 * rate), "overlap \(Double(overlap) / rate) s")
        let lengthA = Int(refA.frameLength), lengthB = Int(refB.frameLength)
        let mixStart = lengthA - overlap
        let outA = refA.floatChannelData![0], outB = refB.floatChannelData![0]
        // A untouched up to the fade, B untouched after it.
        #expect(Array(output[0][0..<mixStart]) == Array(UnsafeBufferPointer(start: outA, count: mixStart)))
        let afterFade = mixStart + overlap
        #expect(Array(output[0][afterFade..<(mixStart + lengthB)])
                == Array(UnsafeBufferPointer(start: outB + overlap, count: lengthB - overlap)))
        // In the overlap, both, along the curves.
        for i in stride(from: 0, to: overlap, by: overlap / 7) {
            let t = (Float(i) + 0.5) / Float(overlap)
            let expected = outA[mixStart + i] * cos(t * .pi / 2) + outB[i] * sin(t * .pi / 2)
            #expect(abs(output[0][mixStart + i] - expected) < 1e-6)
        }
    }

    @Test func gainScalesEverySample() async throws {
        let a = try file(1)
        let ref = try FLACTests.reference(a)
        let player = makePlayer()
        player.load(AudioEnginePlayer.Item(id: UUID()) { GainedSource(try await FLACTrackSource(FileByteSource(url: a)), gain: 0.5) })
        player.play()
        var output: [[Float]] = [[], []]
        try await render(player, seconds: 1, into: &output)
        let expected = (0..<output[0].count).map { ref.floatChannelData![0][$0] * 0.5 }
        #expect(output[0] == expected)
    }

    /// Repeat One lines up the same item again: it must play twice, back to back,
    /// and report the restart.
    @Test func repeatsTheSameItem() async throws {
        let a = try file(1)
        let ref = try FLACTests.reference(a)
        let player = makePlayer()
        let same = item(a)
        var advanced: [UUID] = []
        player.onAdvance = { advanced.append($0) }
        player.load(same, next: same)
        player.play()
        var output: [[Float]] = [[], []]
        let length = Int(ref.frameLength)
        try await render(player, seconds: Double(length) / rate + 1, into: &output)
        #expect(advanced == [same.id])
        let original = Array(UnsafeBufferPointer(start: ref.floatChannelData![0], count: length))
        #expect(Array(output[0][length..<length + Int(rate)]) == Array(original[0..<Int(rate)]))
    }
}
