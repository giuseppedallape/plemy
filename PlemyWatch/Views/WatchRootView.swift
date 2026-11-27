import SwiftUI
import PlexKit

struct WatchRootView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        switch model.phase {
        case .launching, .connecting:
            ProgressView()
        case .needsAccount:
            NeedsAccountView()
        case .linking(let code):
            LinkCodeView(code: code)
        case .ready, .offline:
            WatchHomeView()
        case .failed(let message):
            ScrollView {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.yellow)
                    Text(message)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                    Button("Retry") { Task { await model.retry() } }
                }
            }
        }
    }
}

/// First launch without an account: the iPhone sends it, or link with a code.
private struct NeedsAccountView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "iphone.and.arrow.forward")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                Text("Open Plemy on your iPhone to connect this Watch.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                Button("Use a Code") { model.startLinking() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 4)
        }
    }
}

/// The plex.tv/link flow: show the code, wait for approval.
private struct LinkCodeView: View {
    @Environment(WatchModel.self) private var model
    let code: String

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("Go to plex.tv/link and enter")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                Text(code)
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .foregroundStyle(.tint)
                ProgressView()
                Button("Cancel", role: .cancel) { model.cancelLinking() }
            }
        }
    }
}
