#if os(iOS)
import AVFoundation

/// The SF Symbol of the device audio is playing on: AirPods Max, AirPods Pro, a
/// HomePod… as Apple Music shows it. iOS gives apps no product model, only the
/// device's name, so it goes by that; a device renamed past recognition gets the
/// generic symbol for its kind.
enum OutputDeviceSymbol {
    /// `nil` for the iPhone's own speaker.
    static func current() -> String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first.flatMap(symbol(for:))
    }

    static func symbol(for port: AVAudioSessionPortDescription) -> String? {
        if let named = named(port.portName) { return named }
        switch port.portType {
        case .builtInSpeaker, .builtInReceiver: return nil
        case .airPlay: return "hifispeaker"
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .headphones: return "headphones"
        case .usbAudio: return "cable.connector"
        case .carAudio: return "car"
        case .HDMI: return "tv"
        default: return "speaker.wave.2"
        }
    }

    /// Most specific names first ("AirPods Pro" before "AirPods").
    private static let names: [(String, String)] = [
        ("airpods max", "airpods.max"),
        ("airpods pro", "airpods.pro"),
        ("airpods 4", "airpods.gen4"),
        ("airpods", "airpods"),
        ("powerbeats pro", "beats.powerbeats.pro"),
        ("beats fit pro", "beats.fitpro"),
        ("studio buds", "beats.studiobuds"),
        ("solo buds", "beats.solobuds"),
        ("beats", "beats.headphones"),
        ("homepod mini", "homepod.mini"),
        ("homepod", "homepod"),
        ("apple tv", "appletv"),
    ]

    private static func named(_ name: String) -> String? {
        let name = name.lowercased()
        return names.first { name.contains($0.0) }?.1
    }
}
#endif
