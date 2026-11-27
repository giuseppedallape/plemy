import Foundation

/// Describes this app to Plex. Sent as `X-Plex-*` headers with every request.
public struct PlexClientInfo: Sendable, Hashable {
    /// Stable, unique per installation. Persist it: Plex uses it to identify the device.
    public var identifier: String
    public var product: String
    public var version: String
    public var platform: String
    public var platformVersion: String
    public var device: String
    public var deviceName: String

    public init(
        identifier: String,
        product: String,
        version: String,
        platform: String,
        platformVersion: String,
        device: String,
        deviceName: String
    ) {
        self.identifier = identifier
        self.product = product
        self.version = version
        self.platform = platform
        self.platformVersion = platformVersion
        self.device = device
        self.deviceName = deviceName
    }

    func headers(token: String? = nil) -> [String: String] {
        var headers = [
            "Accept": "application/json",
            "X-Plex-Client-Identifier": identifier,
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Platform": platform,
            "X-Plex-Platform-Version": platformVersion,
            "X-Plex-Device": device,
            "X-Plex-Device-Name": deviceName,
            "X-Plex-Provides": "player",
        ]
        if let token { headers["X-Plex-Token"] = token }
        return headers
    }
}
