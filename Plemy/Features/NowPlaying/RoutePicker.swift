import AVKit
import Combine
import SwiftUI

/// The system AirPlay / output device picker. On iOS it shows the device audio is
/// playing on, as Apple Music does: AirPods Max, a HomePod… and the AirPlay symbol
/// when it's the iPhone's own speaker.
#if os(iOS)
struct RoutePicker: View {
    @State private var device = OutputDeviceSymbol.current()

    var body: some View {
        SystemRoutePicker(showsOwnIcon: device == nil)
            .overlay {
                if let device {
                    Image(systemName: device)
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .allowsHitTesting(false)
                }
            }
            .animation(.default, value: device)
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                .receive(on: DispatchQueue.main)) { _ in
                device = OutputDeviceSymbol.current()
            }
    }
}

/// The picker itself, which opens the system's device list when tapped. Its own
/// icon goes transparent when we draw the device's on top.
private struct SystemRoutePicker: UIViewRepresentable {
    let showsOwnIcon: Bool

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.tintColor = showsOwnIcon ? .secondaryLabel : .clear
        view.activeTintColor = showsOwnIcon ? .tintColor : .clear
    }
}
#else
struct RoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        return view
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}
#endif
