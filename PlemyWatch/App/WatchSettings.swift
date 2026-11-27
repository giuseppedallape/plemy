import SwiftUI
import PlexKit

/// Watch preferences. Downloads default to 320 kbps: lossless 24-bit files fit badly on
/// a Watch, but "Original" stays available for whoever wants it.
@Observable
final class WatchSettings {
    var downloadQuality: PlaybackQuality {
        didSet { UserDefaults.standard.set(downloadQuality.rawValue, forKey: Keys.download) }
    }
    var streamingQuality: PlaybackQuality {
        didSet { UserDefaults.standard.set(streamingQuality.rawValue, forKey: Keys.streaming) }
    }

    private enum Keys {
        static let download = "watch.settings.downloadQuality"
        static let streaming = "watch.settings.streamingQuality"
    }

    init() {
        let defaults = UserDefaults.standard
        downloadQuality = defaults.string(forKey: Keys.download).flatMap(PlaybackQuality.init(rawValue:)) ?? .high
        streamingQuality = defaults.string(forKey: Keys.streaming).flatMap(PlaybackQuality.init(rawValue:)) ?? .high
    }
}

extension PlaybackQuality {
    var watchTitle: LocalizedStringKey {
        switch self {
        case .original: "Original"
        case .high: "320 kbps"
        case .normal: "192 kbps"
        case .low: "128 kbps"
        }
    }
}
