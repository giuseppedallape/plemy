import PlexKit

/// The shared download engine, under the name the app's views use.
typealias DownloadManager = PlexDownloadManager

extension PlexDownloadManager {
    /// Background session identifier of the iPhone/iPad/Mac app (the Watch has its own).
    static let appSessionIdentifier = "dev.plemy.downloads"
}
