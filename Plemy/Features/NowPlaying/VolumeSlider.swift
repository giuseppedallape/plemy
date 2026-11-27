import SwiftUI
#if os(iOS)
import MediaPlayer

/// System volume (hardware buttons stay in sync), styled as a thin Apple Music bar.
/// Uses `MPVolumeView`'s public image API; on the Simulator it shows nothing.
struct VolumeSlider: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            SystemVolumeView()
                .frame(height: 34)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .contain)
    }
}

private struct SystemVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.setMinimumVolumeSliderImage(Self.track(alpha: 0.75), for: .normal)
        view.setMaximumVolumeSliderImage(Self.track(alpha: 0.22), for: .normal)
        view.setVolumeThumbImage(Self.thumb, for: .normal)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}

    /// 7 pt rounded track, stretchable.
    private static func track(alpha: CGFloat) -> UIImage {
        let size = CGSize(width: 8, height: 7)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.white.withAlphaComponent(alpha).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3.5).fill()
        }
        return image.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: 3.5, bottom: 0, right: 3.5))
    }

    /// Invisible thumb with a generous touch target, like Apple Music.
    private static let thumb: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in }
}
#endif
