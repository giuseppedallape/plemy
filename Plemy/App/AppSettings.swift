import Foundation
import Network
import PlexKit
import SwiftUI

/// User preferences, persisted in UserDefaults. The home of everything customizable.
@Observable
final class AppSettings {
    var wifiQuality: PlaybackQuality {
        didSet { save(wifiQuality.rawValue, Keys.wifiQuality) }
    }
    var cellularQuality: PlaybackQuality {
        didSet { save(cellularQuality.rawValue, Keys.cellularQuality) }
    }
    var downloadQuality: PlaybackQuality {
        didSet { save(downloadQuality.rawValue, Keys.downloadQuality) }
    }
    var downloadOverCellular: Bool {
        didSet { save(downloadOverCellular, Keys.downloadOverCellular) }
    }
    /// Brings every track to the same loudness (Plex's analysis), like Sound Check.
    var normalizesVolume: Bool {
        didSet { save(normalizesVolume, Keys.normalizesVolume) }
    }
    /// Seconds of overlap between tracks of different albums; 0 is off (gapless).
    var crossfade: Double {
        didSet { save(crossfade, Keys.crossfade) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    private enum Keys {
        static let wifiQuality = "settings.streaming.wifi"
        static let cellularQuality = "settings.streaming.cellular"
        static let downloadQuality = "settings.downloads.quality"
        static let downloadOverCellular = "settings.downloads.cellular"
        static let normalizesVolume = "settings.playback.normalize"
        static let crossfade = "settings.playback.crossfade"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func quality(_ key: String, _ fallback: PlaybackQuality) -> PlaybackQuality {
            defaults.string(forKey: key).flatMap(PlaybackQuality.init(rawValue:)) ?? fallback
        }
        wifiQuality = quality(Keys.wifiQuality, .original)
        cellularQuality = quality(Keys.cellularQuality, .high)
        downloadQuality = quality(Keys.downloadQuality, .original)
        downloadOverCellular = defaults.object(forKey: Keys.downloadOverCellular) as? Bool ?? false
        normalizesVolume = defaults.object(forKey: Keys.normalizesVolume) as? Bool ?? true
        crossfade = defaults.object(forKey: Keys.crossfade) as? Double ?? 0
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
    }
}

extension PlaybackQuality {
    var title: LocalizedStringKey {
        switch self {
        case .original: "Original"
        case .high: "High · 320 kbps"
        case .normal: "Normal · 192 kbps"
        case .low: "Data Saver · 128 kbps"
        }
    }
}

/// Whether the current connection is cellular / metered, to pick the streaming quality.
@Observable
final class NetworkMonitor {
    private(set) var isExpensive = false
    private(set) var isConnected = true

    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        // @Sendable: NWPathMonitor calls back on its own queue.
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let expensive = path.isExpensive
            let connected = path.status == .satisfied
            Task { @MainActor in
                self?.isExpensive = expensive
                self?.isConnected = connected
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.plemy.network"))
    }
}
