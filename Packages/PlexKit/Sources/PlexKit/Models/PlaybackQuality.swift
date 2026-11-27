import Foundation

/// How a track is delivered: the original file, or converted by the server's transcoder.
public enum PlaybackQuality: String, Codable, CaseIterable, Sendable, Identifiable {
    /// The file as it is on the server (FLAC stays lossless).
    case original
    case high
    case normal
    case low

    public var id: String { rawValue }

    /// Target bitrate in kbps for transcoded qualities; `nil` for the original file.
    public var bitrate: Int? {
        switch self {
        case .original: nil
        case .high: 320
        case .normal: 192
        case .low: 128
        }
    }

    /// Bytes a track of `duration` seconds is expected to take, for progress and storage estimates.
    public func estimatedBytes(duration: TimeInterval) -> Int64? {
        guard let bitrate else { return nil }
        return Int64(duration * Double(bitrate) * 1000 / 8)
    }
}

/// Delivery protocol for transcoded audio.
public enum TranscodeProtocol: String, Sendable {
    /// HLS playlist: best for streaming (AVPlayer seeks and buffers natively).
    case hls
    /// One progressive file: needed for downloads.
    case http
}
