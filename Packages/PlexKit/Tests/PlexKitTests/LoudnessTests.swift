import Foundation
import Testing
@testable import PlexKit

@Suite struct LoudnessTests {
    /// "Time" as analysed by Plex: -14.62 LUFS, gain -6.68 dB, peak 0.80.
    let time = TrackLoudness(loudness: -14.62, gain: -6.68, albumGain: -6.68, peak: 0.799576, albumPeak: 0.964954)

    @Test func bringsATrackToTheTarget() {
        #expect(abs(time.gainDB(albumMode: false) - (-1.38)) < 0.001)
    }

    @Test func albumModeKeepsTheAlbumsBalance() {
        // A quieter track on the same album (same Plex reference, -21.3): its album gain is the album's.
        let quiet = TrackLoudness(loudness: -22, gain: 0.70, albumGain: -6.68)
        // Same album, same shift: the two tracks keep their 7.38 dB difference.
        let loudGain = time.gainDB(albumMode: true)
        let quietGain = quiet.gainDB(albumMode: true)
        #expect(abs(loudGain - quietGain) < 0.001)
    }

    @Test func neverBoostsPastFullScale() {
        let quietButPeaky = TrackLoudness(loudness: -30, gain: 12, peak: 0.9)
        // 14 dB would be needed for -16 LUFS, but the peak allows only ~0.9 dB.
        #expect(abs(quietButPeaky.gainDB(albumMode: false) - (-20 * log10(0.9))) < 0.001)
        #expect(quietButPeaky.linearGain(albumMode: false) * 0.9 <= 1.0001)
    }

    @Test func decodesPlexStrings() throws {
        let json = """
        {"id":1,"streamType":2,"codec":"flac","albumGain":"-6.68","albumPeak":"0.964954","gain":"-6.68","loudness":"-14.62","peak":"0.799576","samplingRate":96000}
        """
        let stream = try JSONDecoder().decode(PlexStream.self, from: Data(json.utf8))
        #expect(TrackLoudness(stream: stream) == time)
    }
}
