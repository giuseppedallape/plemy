#if !os(watchOS)
import AudioToolbox
import Foundation

extension PlexServerClient {
    /// How to open `track` for `AudioEnginePlayer`:
    /// - a download plays from its file;
    /// - the original FLAC streams by byte ranges (lossless, exact seeks, nothing converted);
    /// - anything else is a server transcode to MP3 at `quality`, restarted at the
    ///   seek position when seeking.
    public func audioSource(for track: PlexMetadata, quality: PlaybackQuality, localFile: URL?)
        -> @Sendable () async throws -> any AudioTrackSource {
        if let localFile { return AudioSources.file(localFile) }
        let isFLAC = (track.media?.first?.audioCodec ?? track.primaryPart?.container)?.lowercased() == "flac"
        if quality.bitrate == nil, isFLAC, let url = directStreamURL(for: track) {
            let session = http.session
            return { try await FLACTrackSource(HTTPByteSource(url: url, session: session)) }
        }
        // Not FLAC (or a lower quality asked for): the server converts.
        let bitrate = quality.bitrate ?? 320
        let server = self
        return {
            // One transcode session per stream: a seek ends the previous one, and so does
            // dropping the track (the sessions object goes with the source).
            let sessions = TranscodeSessions(server: server)
            return ProgressiveTrackSource.plexTranscode(session: server.http.session) { offset in
                server.transcodedStreamURL(for: track, bitrate: bitrate, protocol: .http,
                                           sessionID: sessions.next(), offset: offset)
            } prepare: { url in
                await server.prepareTranscode(url)
            }
        }
    }
}
#endif

#if !os(watchOS)
/// The transcode sessions one track opens, one at a time.
final class TranscodeSessions: @unchecked Sendable {
    private let server: PlexServerClient
    private let lock = NSLock()
    private var current: String?

    init(server: PlexServerClient) { self.server = server }

    /// A new session ID, ending the previous session.
    func next() -> String {
        let id = UUID().uuidString
        let previous = lock.withLock { () -> String? in
            defer { current = id }
            return current
        }
        if let previous { stop(previous) }
        return id
    }

    deinit {
        if let current { stop(current) }
    }

    private func stop(_ id: String) {
        let server = server
        Task.detached { await server.stopTranscode(session: id) }
    }
}

/// Openers that need no server.
public enum AudioSources {
    /// A downloaded file: FLAC through our reader (exact seeks), anything else through
    /// the system.
    public static func file(_ url: URL) -> @Sendable () async throws -> any AudioTrackSource {
        {
            if let source = try? await FLACTrackSource(FileByteSource(url: url)) { return source }
            return try FileTrackSource(url: url)
        }
    }
}
#endif
