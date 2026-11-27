import SwiftUI

/// Square artwork from the Plex photo transcoder, with a placeholder.
struct ArtworkView: View {
    @Environment(Library.self) private var library

    let path: String?
    /// Approximate on-screen size in points; picks the image resolution.
    var size: CGFloat = 200
    var cornerRadius: CGFloat = 8
    var isCircle = false

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncImage(url: library.imageURL(path, points: size), transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            }
            .clipShape(shape)
            .overlay { shape.stroke(.primary.opacity(0.08), lineWidth: 0.5) }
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
