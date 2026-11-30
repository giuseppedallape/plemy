import SwiftUI
import PlexKit

/// Square artwork from the Plex photo transcoder, with a placeholder.
struct ArtworkView: View {
    /// Optional: offline mode has no server, and covers come from downloads instead.
    @Environment(Library.self) private var library: Library?

    let path: String?
    /// Approximate on-screen size in points; picks the image resolution.
    var size: CGFloat = 200
    var cornerRadius: CGFloat = 8
    var isCircle = false
    /// Hairline edge that keeps white covers from melting into the page. Off for
    /// full-bleed photos.
    var showsBorder = true

    /// Last loaded image. Kept while a new URL loads, so switching tracks
    /// swaps covers instead of flashing the placeholder.
    @State private var image: PlatformImage?

    var body: some View {
        let url = library?.imageURL(path, points: size)
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let shown = url.flatMap(ImageCache.shared.cached) ?? image {
                    Image(platformImage: shown)
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipShape(shape)
            .overlay { shape.stroke(.primary.opacity(showsBorder ? 0.08 : 0), lineWidth: 0.5) }
            .task(id: url?.absoluteString ?? path) {
                if let url, let cached = ImageCache.shared.cached(url) {
                    image = cached
                    return
                }
                var loaded: PlatformImage?
                if let url {
                    loaded = await ImageCache.shared.image(for: url)
                }
                // Offline, or the server didn't answer: the cover saved with a download.
                if loaded == nil, let file = DownloadFiles.existingArtworkFile(for: path) {
                    loaded = await ImageCache.shared.image(contentsOf: file)
                }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            }
    }

    private var shape: AnyShape {
        isCircle ? AnyShape(.circle) : AnyShape(.rect(cornerRadius: cornerRadius))
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(.fill.tertiary)
            Image(systemName: isCircle ? "music.microphone" : "music.note")
                .font(.system(size: max(size / 4, 12)))
                .foregroundStyle(.tertiary)
        }
    }
}
