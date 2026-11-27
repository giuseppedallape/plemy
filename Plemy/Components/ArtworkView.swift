import SwiftUI

/// Square artwork from the Plex photo transcoder, with a placeholder.
struct ArtworkView: View {
    @Environment(Library.self) private var library

    let path: String?
    /// Approximate on-screen size in points; picks the image resolution.
    var size: CGFloat = 200
    var cornerRadius: CGFloat = 8
    var isCircle = false

    /// Last loaded image. Kept while a new URL loads, so switching tracks
    /// swaps covers instead of flashing the placeholder.
    @State private var image: PlatformImage?

    var body: some View {
        let url = library.imageURL(path, points: size)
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
            .overlay { shape.stroke(.primary.opacity(0.08), lineWidth: 0.5) }
            .task(id: url) {
                guard let url else {
                    image = nil
                    return
                }
                if let cached = ImageCache.shared.cached(url) {
                    image = cached
                    return
                }
                let loaded = await ImageCache.shared.image(for: url)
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
