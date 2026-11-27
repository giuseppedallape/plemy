import SwiftUI
import PlexKit

/// Thin circular progress, like Apple Music's download ring.
struct ProgressRing: View {
    let progress: Double
    var lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle()
                .stroke(.secondary.opacity(0.3), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(progress, 0.03))
                .stroke(.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: progress)
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Downloading"))
        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
    }
}

/// Small trailing mark on a track row: downloaded, or a progress ring while downloading.
struct DownloadIndicator: View {
    @Environment(DownloadManager.self) private var downloads
    let track: PlexMetadata

    var body: some View {
        switch downloads.state(of: track) {
        case .downloaded:
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Downloaded"))
        case .downloading(let progress):
            ProgressRing(progress: progress, lineWidth: 2)
                .frame(width: 13, height: 13)
        case nil:
            EmptyView()
        }
    }
}

/// Toolbar button for an album or playlist: download, progress, or downloaded (with remove).
struct DownloadToolbarButton: View {
    @Environment(DownloadManager.self) private var downloads
    let tracks: [PlexMetadata]

    @State private var confirmsRemoval = false

    var body: some View {
        Group {
            switch downloads.state(of: tracks) {
            case nil:
                Button("Download", systemImage: "arrow.down") {
                    downloads.download(tracks)
                }
            case .downloading(let progress):
                ProgressRing(progress: progress)
                    .frame(width: 20, height: 20)
                    .padding(4)
            case .downloaded:
                Button("Remove Download", systemImage: "arrow.down.circle.fill") {
                    confirmsRemoval = true
                }
                .tint(.accentColor)
            }
        }
        .sensoryFeedback(.success, trigger: downloads.state(of: tracks) == .downloaded) { _, done in done }
        .confirmationDialog("Remove Download", isPresented: $confirmsRemoval, titleVisibility: .hidden) {
            Button("Remove Download", role: .destructive) { downloads.remove(tracks) }
        } message: {
            Text("The music stays in your Plex library and can be downloaded again.")
        }
    }
}
