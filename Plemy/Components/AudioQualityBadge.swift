import SwiftUI
import PlexKit

/// "⌇ Lossless" / "⌇ Hi-Res Lossless", like Apple Music. Shows nothing for lossy files.
struct AudioQualityBadge: View {
    let quality: AudioQuality
    /// Adds "24 bit · 96 kHz" next to the label.
    var showsDetail = false

    var body: some View {
        if quality.isLossless {
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                Text(quality.isHiRes ? "Hi-Res Lossless" : "Lossless")
                if showsDetail, let detail = quality.detailText {
                    Text("· \(detail)")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Same place for a stream converted by the server ("192 kbps").
struct StreamQualityBadge: View {
    let quality: PlaybackQuality

    var body: some View {
        if let bitrate = quality.bitrate {
            Text("\(bitrate) kbps")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

extension AudioQuality {
    /// "24 bit · 96 kHz" (locale-aware decimal: "44,1 kHz" in Italian).
    var detailText: String? {
        var parts: [String] = []
        if let bitDepth { parts.append("\(bitDepth) bit") }
        if let sampleRate {
            let kHz = (Double(sampleRate) / 1000).formatted(.number.precision(.fractionLength(0...1)))
            parts.append("\(kHz) kHz")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension Library {
    /// Bit depth and sample rate need the track's own metadata request; cached per track.
    func audioQuality(of track: PlexMetadata) async -> AudioQuality? {
        if let cached = qualityCache[track.ratingKey] { return cached }
        if let quality = track.audioQuality, quality.bitDepth != nil {
            qualityCache[track.ratingKey] = quality
            return quality
        }
        let quality = (try? await server.metadata(track.ratingKey))?.audioQuality ?? track.audioQuality
        if let quality { qualityCache[track.ratingKey] = quality }
        return quality
    }
}
