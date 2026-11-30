import Foundation
import NaturalLanguage
import SwiftUI
import Translation
import PlexKit

/// On-device translation (Apple's Translation framework, the engine of the Translate
/// app) into the iPhone's language. Nothing leaves the device.
enum TranslationSupport {
    static var target: Locale.Language { Locale.current.language }

    /// The language `text` is written in, when it isn't the user's own and the system can
    /// translate it; nil means "nothing to translate".
    static func sourceLanguage(of text: String) async -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else { return nil }
        let source = Locale.Language(identifier: dominant.rawValue)
        guard source.languageCode != target.languageCode else { return nil }
        let status = await LanguageAvailability().status(from: source, to: target)
        return status == .unsupported ? nil : source
    }

    /// Translates numbered pieces of text in one batch; keys match the input's.
    nonisolated static func translate(_ pieces: [Int: String], with session: TranslationSession) async -> [Int: String] {
        let requests = pieces
            .filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { TranslationSession.Request(sourceText: $0.value, clientIdentifier: String($0.key)) }
        // TranslationSession isn't marked Sendable, but it's made to be used from the
        // translationTask closure that hands it over, which is exactly what happens here.
        nonisolated(unsafe) let session = session
        guard !requests.isEmpty, let responses = try? await session.translations(from: requests) else { return [:] }
        var result: [Int: String] = [:]
        for response in responses {
            if let key = response.clientIdentifier.flatMap(Int.init) { result[key] = response.targetText }
        }
        return result
    }
}

extension Library {
    /// Lyrics by track, fetched once per session.
    func lyrics(for track: PlexMetadata) async -> Lyrics? {
        if let cached = lyricsCache[track.ratingKey] { return cached }
        if noLyrics.contains(track.ratingKey) { return nil }
        do {
            let lyrics = try await server.lyrics(for: track)
            if let lyrics {
                lyricsCache[track.ratingKey] = lyrics
            } else {
                noLyrics.insert(track.ratingKey)
            }
            return lyrics
        } catch {
            // Not remembered: the server may have them a moment later.
            return nil
        }
    }
}
