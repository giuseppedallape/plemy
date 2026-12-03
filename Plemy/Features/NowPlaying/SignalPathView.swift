import AVFoundation
import PlexKit
import SwiftUI

/// Where the sound comes from and what happens to it on the way: source file, server
/// conversion, normalization, and the output with its real sample rate. Tells, plainly,
/// whether the music reaches the speakers untouched.
struct SignalPathView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(\.dismiss) private var dismiss
    let quality: AudioQuality?

    @State private var route = OutputRoute.current()

    var body: some View {
        NavigationStack {
            List {
                Section("Source") {
                    row("doc.waveform", sourceTitle, sourceDetail)
                }
                Section("Processing") {
                    if let delivered = player.currentDeliveredQuality, let bitrate = delivered.bitrate {
                        row("arrow.triangle.2.circlepath", Text("Converted by the server"), Text("MP3 · \(bitrate) kbps"))
                    } else {
                        row("checkmark.seal", Text("Decoded lossless"), Text("Nothing converted"))
                    }
                    if let gain = player.currentAppliedGain {
                        row("speaker.wave.2", Text("Volume normalized"), Text(gain.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always())) + " dB"))
                    }
                    if let output = player.outputFormat, output.sampleRate != player.hardwareSampleRate, player.hardwareSampleRate > 0 {
                        row("waveform.path", Text("Resampled"), Text("\(kHz(output.sampleRate)) → \(kHz(player.hardwareSampleRate))"))
                    }
                }
                Section {
                    row(route.symbol, Text(route.name), Text(route.kind))
                    if player.hardwareSampleRate > 0 {
                        row("dial.medium", Text("Output rate"), Text(kHz(player.hardwareSampleRate)))
                    }
                } header: {
                    Text("Output")
                } footer: {
                    if let note = route.note { Text(note) }
                }
                Section {
                    Label {
                        Text(verdict.title).font(.headline)
                        Text(verdict.detail).foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: verdict.isPerfect ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(verdict.isPerfect ? .green : .secondary)
                    }
                    .listRowBackground(Self.rowBackground)
                }
            }
            .navigationTitle("Signal Path")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            route = OutputRoute.current()
        }
        #endif
    }

    private func row(_ symbol: String, _ title: Text, _ detail: Text) -> some View {
        LabeledContent {
            detail
        } label: {
            Label { title } icon: { Image(systemName: symbol) }
        }
        .listRowBackground(Self.rowBackground)
    }

    /// Lets the player's colour through, as Apple Music's sheets do.
    private static let rowBackground = Color.white.opacity(0.1)

    private var sourceTitle: Text {
        Text(quality?.codec.uppercased() ?? "—")
    }

    private var sourceDetail: Text {
        Text(quality?.detailText ?? "")
    }

    private func kHz(_ rate: Double) -> String {
        (rate / 1000).formatted(.number.precision(.fractionLength(0...1))) + " kHz"
    }

    private var verdict: (isPerfect: Bool, title: LocalizedStringKey, detail: LocalizedStringKey) {
        let lossless = quality?.isLossless == true && player.currentDeliveredQuality?.bitrate == nil
        let rateMatches = player.outputFormat.map { $0.sampleRate == player.hardwareSampleRate } ?? false
        if !lossless {
            return (false, "Lossy along the way", "The source or the stream is compressed with loss.")
        }
        if route.isLossy {
            return (false, "Lossless up to the phone", "The file plays untouched, but this output compresses the sound again on its way.")
        }
        if player.currentAppliedGain != nil {
            return (false, "Lossless, level adjusted", "Normalization changes the volume, so the samples aren't bit-perfect. Turn it off in Settings for a bit-perfect signal.")
        }
        if !rateMatches {
            return (false, "Lossless, resampled", "This output works at another sample rate, so the sound is converted to it.")
        }
        return (true, "Bit-perfect", "Every sample of the file reaches the output untouched.")
    }
}

/// The current audio output, described for people.
struct OutputRoute {
    var name: String
    var kind: LocalizedStringKey
    var symbol: String
    var isLossy: Bool
    var note: LocalizedStringKey?

    static func current() -> OutputRoute {
        #if os(iOS)
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return OutputRoute(name: "—", kind: "", symbol: "speaker.slash", isLossy: false)
        }
        // A USB device can report itself as plain headphones (AirPods Max on the cable
        // do): its USB audio engine gives it away.
        let isUSB = port.portType == .usbAudio || port.uid.hasPrefix("AppleUSBAudioEngine")
        // The device's own symbol (AirPods Max, HomePod…), else the one for its kind.
        let device = OutputDeviceSymbol.symbol(for: port)
        if isUSB {
            return OutputRoute(name: port.portName, kind: "USB", symbol: device ?? "cable.connector", isLossy: false,
                               note: "USB audio: the hardware follows the song's sample rate when it supports it.")
        }
        switch port.portType {
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            return OutputRoute(name: port.portName, kind: "Bluetooth", symbol: device ?? "headphones", isLossy: true,
                               note: "Bluetooth sends compressed audio (AAC), whatever the source. For lossless, connect by cable: on AirPods Max with USB-C, plug in the cable and choose \u{201C}USB audio\u{201D} among the outputs, or turn Bluetooth off.")
        case .airPlay:
            return OutputRoute(name: port.portName, kind: "AirPlay", symbol: device ?? "airplayaudio", isLossy: false,
                               note: "AirPlay carries lossless audio, at the resolution the AirPlay protocol uses rather than the file's.")
        case .headphones, .lineOut:
            return OutputRoute(name: port.portName, kind: "Wired", symbol: device ?? "headphones", isLossy: false)
        case .HDMI:
            return OutputRoute(name: port.portName, kind: "HDMI", symbol: "tv", isLossy: false)
        case .builtInSpeaker:
            return OutputRoute(name: port.portName, kind: "Speaker", symbol: "iphone", isLossy: false)
        case .carAudio:
            return OutputRoute(name: port.portName, kind: "CarPlay", symbol: "car", isLossy: false)
        default:
            return OutputRoute(name: port.portName, kind: "", symbol: "speaker.wave.2", isLossy: false)
        }
        #else
        return OutputRoute(name: "Mac", kind: "System output", symbol: "desktopcomputer", isLossy: false)
        #endif
    }
}
