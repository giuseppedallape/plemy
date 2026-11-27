import SwiftUI
#if os(iOS)
import AVFoundation
import MediaPlayer

/// Apple Music–style volume bar for the system volume.
///
/// Drawn with `ElasticBar`, like the progress bar. The level is read live from
/// `AVAudioSession.outputVolume`, so the hardware buttons move it too. Setting the
/// system volume is only possible through `MPVolumeView`, so a hidden one sits in the
/// hierarchy; while it's on screen iOS also skips its own volume overlay.
struct VolumeSlider: View {
    @State private var volume = SystemVolume()
    @State private var dragValue: Double?

    private var isDragging: Bool { dragValue != nil }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
                .frame(width: 22)
            ElasticBar(value: volume.level, dragValue: $dragValue, onChange: { volume.set($0) })
            Image(systemName: "speaker.wave.3.fill")
                .frame(width: 22)
        }
        .font(.caption)
        .foregroundStyle(isDragging ? .primary : .secondary)
        .scaleEffect(isDragging ? 1.03 : 1)
        .animation(.spring(duration: 0.3, bounce: 0.25), value: isDragging)
        .background {
            HiddenVolumeView(view: volume.volumeView)
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Volume"))
        .accessibilityValue(Text(volume.level, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            let step = 1.0 / 16
            switch direction {
            case .increment: volume.set(min(volume.level + step, 1))
            case .decrement: volume.set(max(volume.level - step, 0))
            @unknown default: break
            }
        }
    }
}

/// System output volume, observed and settable.
@Observable
final class SystemVolume {
    private(set) var level: Double

    @ObservationIgnored let volumeView: MPVolumeView = {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        // Must stay in the hierarchy and not fully transparent to keep working.
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        return view
    }()

    @ObservationIgnored private var observation: NSKeyValueObservation?

    init() {
        let session = AVAudioSession.sharedInstance()
        level = Double(session.outputVolume)
        // @Sendable: KVO calls back on whichever thread changed the value.
        observation = session.observe(\.outputVolume, options: [.new]) { @Sendable [weak self] _, change in
            guard let new = change.newValue else { return }
            Task { @MainActor in self?.level = Double(new) }
        }
    }

    func set(_ value: Double) {
        level = value
        guard let slider = volumeView.subviews.lazy.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(Float(value), animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

private struct HiddenVolumeView: UIViewRepresentable {
    let view: MPVolumeView

    func makeUIView(context: Context) -> MPVolumeView { view }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
#endif
