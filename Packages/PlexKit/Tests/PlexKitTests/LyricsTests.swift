import Testing
@testable import PlexKit

@Suite struct LyricsTests {
    @Test func parsesTimedLRC() {
        let lrc = """
        [au:Someone]
        [by:Lyrics © Publisher]

        [00:05.09]There's a fire starting in my heart
        [00:09.40]Reaching a fever pitch
        [00:42.37]
        [00:42.37]
        [00:50.00][01:30.50]Chorus line
        """
        let lyrics = Lyrics.parse(lrc, timed: true)
        #expect(lyrics.isTimed)
        #expect(lyrics.credits == "Lyrics © Publisher")
        #expect(lyrics.lines.map(\.text) == [
            "There's a fire starting in my heart", "Reaching a fever pitch", "", "Chorus line", "Chorus line",
        ])
        #expect(lyrics.lines[0].time == 5.09)
        #expect(lyrics.lines[4].time == 90.5)
        #expect(lyrics.lineIndex(at: 3) == nil)
        #expect(lyrics.lineIndex(at: 10) == 1)
        #expect(lyrics.lineIndex(at: 60) == 3)
    }

    @Test func parsesPlainText() {
        let lyrics = Lyrics.parse("\nFirst line\n\nSecond line\n\n", timed: false)
        #expect(!lyrics.isTimed)
        #expect(lyrics.lines.map(\.text) == ["First line", "", "Second line"])
        #expect(lyrics.lineIndex(at: 10) == nil)
    }
}
