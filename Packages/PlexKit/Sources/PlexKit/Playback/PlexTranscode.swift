import AVFoundation
import Foundation

extension PlexServerClient {
    /// Whether `url` is a transcoder URL (needs `prepareTranscode(_:)` before use).
    public static func isTranscode(_ url: URL) -> Bool {
        url.path().contains("/transcode/universal/start")
    }
}
