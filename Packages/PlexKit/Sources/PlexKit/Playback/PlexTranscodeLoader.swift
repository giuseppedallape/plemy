import AVFoundation
import Foundation

extension PlexServerClient {
    /// Whether `url` is a transcoder URL (needs `prepareTranscode(_:)` before use).
    public static func isTranscode(_ url: URL) -> Bool {
        url.path().contains("/transcode/universal/start")
    }
}

// AVAssetResourceLoader doesn't exist on watchOS: the Watch player calls
// `prepareTranscode(_:)` itself before creating each item.
#if !os(watchOS)
/// Makes Plex HLS transcodes playable by `AVPlayer`.
///
/// Plex only starts an HLS transcode after a `decision` request for the same session,
/// but AVPlayer fetches the playlist URL directly. This loader owns that first request:
/// the asset uses a private URL scheme, the loader calls `decision`, then `start.m3u8`,
/// and hands back the playlist with absolute URLs, so everything after it (variant
/// playlist, segments) goes straight to the server.
public final class PlexTranscodeLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// Private schemes standing in for https / http.
    private static let secureScheme = "plemy-hls-s"
    private static let plainScheme = "plemy-hls"

    private let queue = DispatchQueue(label: "dev.plemy.transcode-loader")
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Whether `url` is a Plex HLS transcode that needs this loader.
    public static func handles(_ url: URL) -> Bool {
        url.path().hasSuffix("/transcode/universal/start.m3u8")
    }

    /// An asset for a Plex HLS transcode URL, wired to this loader.
    public func asset(for url: URL) -> AVURLAsset {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? Self.secureScheme : Self.plainScheme
        let asset = AVURLAsset(url: components.url ?? url)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    public func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let wrapped = loadingRequest.request.url, let startURL = Self.realURL(from: wrapped) else { return false }
        let session = session
        let request = loadingRequest
        Task {
            do {
                let playlist = try await Self.playlist(for: startURL, session: session)
                request.dataRequest?.respond(with: playlist)
                request.finishLoading()
            } catch {
                request.finishLoading(with: error)
            }
        }
        return true
    }

    // MARK: Helpers

    private static func realURL(from wrapped: URL) -> URL? {
        var components = URLComponents(url: wrapped, resolvingAgainstBaseURL: false)
        switch components?.scheme {
        case secureScheme: components?.scheme = "https"
        case plainScheme: components?.scheme = "http"
        default: return nil
        }
        return components?.url
    }

    /// `decision` then `start.m3u8`, returning the master playlist with absolute URLs.
    private static func playlist(for startURL: URL, session: URLSession) async throws -> Data {
        var decision = URLComponents(url: startURL, resolvingAgainstBaseURL: false)!
        decision.path = decision.path.replacingOccurrences(of: "/start.m3u8", with: "/decision")
        if let decisionURL = decision.url {
            var request = URLRequest(url: decisionURL)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            _ = try await session.data(for: request)
        }

        let (data, response) = try await session.data(from: startURL)
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
            throw PlexError.http(status: status)
        }
        let text = String(decoding: data, as: UTF8.self)
        let absolute = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                      let resolved = URL(string: trimmed, relativeTo: startURL)?.absoluteURL else { return String(line) }
                return resolved.absoluteString
            }
            .joined(separator: "\n")
        return Data(absolute.utf8)
    }
}
#endif
