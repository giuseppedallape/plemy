import Foundation

/// A song's lyrics: timed lines (LRC) when the server has them, plain text otherwise.
public struct Lyrics: Sendable, Equatable {
    public struct Line: Sendable, Equatable, Identifiable {
        public let id: Int
        /// Seconds from the start; nil for plain lyrics.
        public let time: TimeInterval?
        /// Empty for an instrumental pause in timed lyrics.
        public let text: String
    }

    public let lines: [Line]
    public let isTimed: Bool
    /// "Lyrics © …" from the LRC header, when present.
    public let credits: String?

    /// The line being sung at `time` (timed lyrics only).
    public func lineIndex(at time: TimeInterval) -> Int? {
        guard isTimed else { return nil }
        var found: Int?
        for (index, line) in lines.enumerated() {
            guard let start = line.time else { continue }
            if start <= time { found = index } else { break }
        }
        return found
    }

    /// Parses LRC (`[mm:ss.xx]text`, several tags per line allowed, `[by:…]`-style
    /// header tags skipped) or plain text.
    public static func parse(_ text: String, timed: Bool) -> Lyrics {
        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard timed else {
            let lines = rawLines.enumerated().map { Line(id: $0.offset, time: nil, text: $0.element.trimmingCharacters(in: .whitespaces)) }
            return Lyrics(lines: trimmed(lines), isTimed: false, credits: nil)
        }

        var stamped: [(time: TimeInterval, text: String)] = []
        var credits: String?
        for raw in rawLines {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            var times: [TimeInterval] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let time = Self.time(from: tag) {
                    times.append(time)
                } else if tag.hasPrefix("by:") {
                    credits = String(tag.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                rest = rest[rest.index(after: close)...]
            }
            let words = rest.trimmingCharacters(in: .whitespaces)
            for time in times { stamped.append((time, words)) }
        }
        stamped.sort { $0.time < $1.time }

        var lines: [Line] = []
        for entry in stamped {
            // Two pauses in a row, or a pause at the very start, add nothing.
            if entry.text.isEmpty, lines.last?.text.isEmpty ?? true { continue }
            lines.append(Line(id: lines.count, time: entry.time, text: entry.text))
        }
        if lines.last?.text.isEmpty == true { lines.removeLast() }
        return Lyrics(lines: lines, isTimed: !lines.isEmpty, credits: credits)
    }

    /// "mm:ss.xx" / "mm:ss" → seconds.
    private static func time(from tag: Substring) -> TimeInterval? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { return nil }
        return minutes * 60 + seconds
    }

    private static func trimmed(_ lines: [Line]) -> [Line] {
        var lines = lines
        while lines.first?.text.isEmpty == true { lines.removeFirst() }
        while lines.last?.text.isEmpty == true { lines.removeLast() }
        return lines.enumerated().map { Line(id: $0.offset, time: nil, text: $0.element.text) }
    }

    public var isEmpty: Bool { lines.allSatisfy(\.text.isEmpty) }
}

extension PlexServerClient {
    /// The track's lyrics, timed when available. Nil when the server has none.
    public func lyrics(for track: PlexMetadata) async throws -> Lyrics? {
        // Plex serves agent lyrics (LyricFind) only after a plain metadata request for the
        // track (which seems to start fetching them), then one that asks for them; skip
        // either and the stream answers 404. Found by trial on a real server.
        _ = try? await metadata(track.ratingKey)
        let details = try await container("/library/metadata/\(track.ratingKey)", query: [
            URLQueryItem(name: "includeLyrics", value: "1"),
        ]).metadata.first
        let streams = details?.primaryPart?.streams.filter { $0.streamType == 4 } ?? []
        let stream = streams.first { $0.format == "lrc" } ?? streams.first
        guard let stream, let key = stream.key else { return nil }
        let data: Data
        do {
            data = try await rawData(key, accept: "*/*")
        } catch PlexError.http(status: 404) {
            // The server fetches agent lyrics when asked; give it a moment, then ask again.
            try await Task.sleep(for: .seconds(1.5))
            data = try await rawData(key, accept: "*/*")
        }
        let lyrics = Lyrics.parse(String(decoding: data, as: UTF8.self), timed: stream.format == "lrc")
        return lyrics.isEmpty ? nil : lyrics
    }
}
