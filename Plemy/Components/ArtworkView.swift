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

    init(path: String?, size: CGFloat = 200, cornerRadius: CGFloat = 8, isCircle: Bool = false, showsBorder: Bool = true) {
        self.path = path
        self.size = size
        self.cornerRadius = cornerRadius
        self.isCircle = isCircle
        self.showsBorder = showsBorder
        // Any copy already seen (even small) beats a placeholder on the first frame.
        _image = State(initialValue: ImageCache.shared.anySize(for: path))
    }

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
                    learn(from: cached)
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
                guard !Task.isCancelled, let loaded else { return }
                learn(from: loaded)
                if image == nil {
                    withAnimation(.easeOut(duration: 0.2)) { image = loaded }
                } else {
                    image = loaded // sharper copy of what's shown: no fade
                }
            }
    }

    /// Every cover shown teaches the caches, so its pages open already sharp and coloured.
    private func learn(from image: PlatformImage) {
        ImageCache.shared.remember(image, for: path)
        PaletteCache.shared.learn(path, from: image)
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
