import Foundation
import PlexKit
#if canImport(UIKit)
import UIKit
#endif

extension PlexClientInfo {
    /// This installation, as Plex should see it. The identifier is created once and kept.
    static func current(defaults: UserDefaults = .standard) -> PlexClientInfo {
        let key = "plex.clientIdentifier"
        let identifier = defaults.string(forKey: key) ?? {
            let new = UUID().uuidString
            defaults.set(new, forKey: key)
            return new
        }()

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(os.majorVersion).\(os.minorVersion)"

        #if os(iOS)
        let platform = "iOS"
        let device = UIDevice.current.model
        let deviceName = UIDevice.current.name
        #else
        let platform = "macOS"
        let device = "Mac"
        let deviceName = Host.current().localizedName ?? "Mac"
        #endif

        return PlexClientInfo(
            identifier: identifier,
            product: "Plemy",
            version: version,
            platform: platform,
            platformVersion: osVersion,
            device: device,
            deviceName: deviceName
        )
    }
}

extension PlexError: @retroactive LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidURL: String(localized: "The server address is not valid.")
        case .unauthorized: String(localized: "Your Plex session has expired. Please sign in again.")
        case .http(let status): String(localized: "The server responded with an error (\(status)).")
        case .decoding: String(localized: "The server sent a response Plemy couldn't read.")
        case .noReachableConnection: String(localized: "Couldn't reach your Plex server. Check that it's online.")
        case .pinExpired: String(localized: "The sign-in request expired. Please try again.")
        case .rateLimited: String(localized: "Plex is receiving too many requests. Wait a minute and try again.")
        }
    }
}
