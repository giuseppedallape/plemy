import SwiftUI
import CoreGraphics
import PlexKit

/// Colours taken from a cover, for pages and the player tinted like Apple Music.
///
/// `background` is the cover's dominant colour, tuned so white text stays readable
/// (very light, plain covers get a light page with dark text instead). `corners` are the
/// four quadrants' colours, darker, for the player's mesh gradient.
nonisolated struct ArtworkPalette: Equatable, Sendable {
    struct RGB: Equatable, Sendable {
        var red, green, blue: Double
        var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    }

    let background: RGB
    /// Top-left, top-right, bottom-left, bottom-right.
    let corners: [RGB]
    let isLight: Bool

    var backgroundColor: Color { background.color }
    var cornerColors: [Color] { corners.map(\.color) }

    // MARK: Extraction

    private static let side = 12

    init?(image: CGImage) {
        let side = Self.side
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        // Rows go top to bottom in the buffer.
        let pixels: [RGB] = stride(from: 0, to: bytes.count, by: 4).map {
            RGB(red: Double(bytes[$0]) / 255, green: Double(bytes[$0 + 1]) / 255, blue: Double(bytes[$0 + 2]) / 255)
        }

        let half = side / 2
        func quadrant(_ x0: Int, _ y0: Int) -> RGB {
            var block: [RGB] = []
            for y in y0..<(y0 + half) {
                for x in x0..<(x0 + half) { block.append(pixels[y * side + x]) }
            }
            return Self.average(block)
        }
        let quadrants = [quadrant(0, 0), quadrant(half, 0), quadrant(0, half), quadrant(half, half)]

        let dominant = Self.dominant(pixels)
        let hsb = HSB(dominant)
        if hsb.brightness > 0.78 && hsb.saturation < 0.22 {
            // A white or pale cover: light page, like Apple Music does.
            background = HSB(hue: hsb.hue, saturation: min(hsb.saturation, 0.12), brightness: max(hsb.brightness, 0.9)).rgb
            isLight = true
        } else {
            background = HSB(
                hue: hsb.hue,
                saturation: min(hsb.saturation * 1.25, 0.85),
                brightness: min(max(hsb.brightness, 0.24), 0.6)
            ).rgb
            isLight = false
        }
        corners = quadrants.map {
            let c = HSB($0)
            return HSB(hue: c.hue, saturation: min(c.saturation * 1.25, 0.9), brightness: min(max(c.brightness, 0.16), 0.52)).rgb
        }
    }

    /// The most present colourful hue (weighted by saturation), or the plain average for
    /// black-and-white covers.
    private static func dominant(_ pixels: [RGB]) -> RGB {
        var buckets = [[RGB]](repeating: [], count: 12)
        var weights = [Double](repeating: 0, count: 12)
        for pixel in pixels {
            let hsb = HSB(pixel)
            guard hsb.saturation > 0.2, hsb.brightness > 0.15 else { continue }
            let bucket = min(Int(hsb.hue * 12), 11)
            buckets[bucket].append(pixel)
            weights[bucket] += hsb.saturation * (0.5 + hsb.brightness)
        }
        guard let best = weights.indices.max(by: { weights[$0] < weights[$1] }),
              Double(buckets[best].count) >= Double(pixels.count) * 0.12 else {
            return average(pixels)
        }
        return average(buckets[best])
    }

    private static func average(_ pixels: [RGB]) -> RGB {
        guard !pixels.isEmpty else { return RGB(red: 0.3, green: 0.3, blue: 0.3) }
        let count = Double(pixels.count)
        return RGB(
            red: pixels.map(\.red).reduce(0, +) / count,
            green: pixels.map(\.green).reduce(0, +) / count,
            blue: pixels.map(\.blue).reduce(0, +) / count
        )
    }

    private struct HSB {
        var hue, saturation, brightness: Double

        init(hue: Double, saturation: Double, brightness: Double) {
            self.hue = hue
            self.saturation = saturation
            self.brightness = brightness
        }

        init(_ rgb: RGB) {
            let maxValue = max(rgb.red, rgb.green, rgb.blue)
            let minValue = min(rgb.red, rgb.green, rgb.blue)
            let delta = maxValue - minValue
            brightness = maxValue
            saturation = maxValue == 0 ? 0 : delta / maxValue
            guard delta > 0 else {
                hue = 0
                return
            }
            var h: Double
            if maxValue == rgb.red {
                h = (rgb.green - rgb.blue) / delta
            } else if maxValue == rgb.green {
                h = 2 + (rgb.blue - rgb.red) / delta
            } else {
                h = 4 + (rgb.red - rgb.green) / delta
            }
            h /= 6
            hue = h < 0 ? h + 1 : h
        }

        var rgb: RGB {
            let h = hue * 6
            let c = brightness * saturation
            let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
            let m = brightness - c
            let (r, g, b): (Double, Double, Double) = switch Int(h) % 6 {
            case 0: (c, x, 0)
            case 1: (x, c, 0)
            case 2: (0, c, x)
            case 3: (0, x, c)
            case 4: (x, 0, c)
            default: (c, 0, x)
            }
            return RGB(red: r + m, green: g + m, blue: b + m)
        }
    }
}

// MARK: - Cache

/// Palettes by artwork path, computed once from the cover already being loaded.
final class PaletteCache {
    static let shared = PaletteCache()

    private var palettes: [String: ArtworkPalette] = [:]
    private var inFlight: [String: Task<ArtworkPalette?, Never>] = [:]

    func cached(_ path: String?) -> ArtworkPalette? {
        path.flatMap { palettes[$0] }
    }

    /// For a page about to open: the palette if known, else computed right away from any
    /// copy of the cover already in memory (a 12×12 sample, well under a millisecond).
    func immediate(_ path: String?) -> ArtworkPalette? {
        guard let path else { return nil }
        if let palette = palettes[path] { return palette }
        guard let cgImage = ImageCache.shared.anySize(for: path)?.cgImageForPalette,
              let palette = ArtworkPalette(image: cgImage) else { return nil }
        palettes[path] = palette
        return palette
    }

    /// Computed in the background from a cover just shown, ready for when it's opened.
    func learn(_ path: String?, from image: PlatformImage) {
        guard let path, palettes[path] == nil, inFlight[path] == nil,
              let cgImage = image.cgImageForPalette else { return }
        let task = Task { await Self.compute(cgImage) }
        inFlight[path] = task
        Task {
            let palette = await task.value
            inFlight[path] = nil
            if let palette, palettes[path] == nil { palettes[path] = palette }
        }
    }

    /// Uses the same image (and cache entry) as a large `ArtworkView` of that path.
    func palette(for path: String?, library: Library?) async -> ArtworkPalette? {
        guard let path else { return nil }
        if let palette = palettes[path] { return palette }
        if let running = inFlight[path] { return await running.value }
        let task = Task { () -> ArtworkPalette? in
            var image = ImageCache.shared.anySize(for: path)
            if image == nil, let url = library?.imageURL(path, points: 600) {
                image = await ImageCache.shared.image(for: url)
            }
            if image == nil, let file = DownloadFiles.existingArtworkFile(for: path) {
                image = await ImageCache.shared.image(contentsOf: file)
            }
            guard let cgImage = image?.cgImageForPalette else { return nil }
            return await Self.compute(cgImage)
        }
        inFlight[path] = task
        let palette = await task.value
        inFlight[path] = nil
        if let palette { palettes[path] = palette }
        return palette
    }

    @concurrent
    nonisolated private static func compute(_ image: CGImage) async -> ArtworkPalette? {
        ArtworkPalette(image: image)
    }
}

private extension PlatformImage {
    var cgImageForPalette: CGImage? {
        #if canImport(UIKit)
        cgImage
        #else
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }
}

// MARK: - Tinted pages

extension View {
    /// Paints the page in the cover's colour (Apple Music style): background, light or dark
    /// text, white or black accents, matching bars. No palette yet → the normal look.
    /// `solidBar: false` leaves the navigation bar see-through, for pages that start
    /// with a full-bleed photo.
    func artworkTinted(_ palette: ArtworkPalette?, solidBar: Bool = true) -> some View {
        modifier(ArtworkTint(palette: palette, solidBar: solidBar))
    }
}

private struct ArtworkTint: ViewModifier {
    let palette: ArtworkPalette?
    let solidBar: Bool
    @Environment(\.colorScheme) private var systemScheme

    func body(content: Content) -> some View {
        let scheme: ColorScheme = palette.map { $0.isLight ? .light : .dark } ?? systemScheme
        content
            .scrollContentBackground(.hidden)
            .background {
                Group {
                    if let palette {
                        palette.backgroundColor
                    } else {
                        Color.clear
                    }
                }
                .ignoresSafeArea()
            }
            .environment(\.colorScheme, scheme)
            .tint(palette.map { $0.isLight ? Color.black : Color.white })
            #if os(iOS)
            // The bar's own buttons (Back) only follow the scheme with a visible bar
            // background: painted in the page colour, it doesn't show.
            .toolbarBackground(palette?.backgroundColor ?? .clear, for: .navigationBar)
            .toolbarBackgroundVisibility(!solidBar ? .hidden : palette == nil ? .automatic : .visible, for: .navigationBar)
            .toolbarColorScheme(palette == nil ? nil : scheme, for: .navigationBar)
            #endif
            .animation(.easeInOut(duration: 0.4), value: palette)
    }
}
