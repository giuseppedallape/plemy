import SwiftUI
import PlexKit

/// Lyrics in the player, Apple Music style.
///
/// Timed lyrics follow the song: the line being sung is bright, the others dim and
/// softly blurred, and the view glides to keep it near the top. Tap a line to jump
/// there. Scrolling by hand sharpens everything and pauses the following for a moment.
/// Plain lyrics are just text to scroll.
struct LyricsView: View {
    let lyrics: Lyrics
    let elapsed: TimeInterval
    /// Line translations, shown under each line; nil hides them.
    let translations: [Int: String]?
    let onSeek: (TimeInterval) -> Void

    @State private var userScrolling = false
    @State private var resumeTask: Task<Void, Never>?

    /// A touch ahead, so a line lights up as it starts rather than after.
    private var current: Int? { lyrics.lineIndex(at: elapsed + 0.3) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: lyrics.isTimed ? 26 : 12) {
                    ForEach(lyrics.lines) { line in
                        lineView(line)
                            .id(line.id)
                    }
                    if let credits = lyrics.credits {
                        Text(credits)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 24)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 28)
                .padding(.bottom, 260)
            }
            .scrollIndicators(.hidden)
            .onScrollPhaseChange { _, phase in
                switch phase {
                case .interacting, .decelerating:
                    resumeTask?.cancel()
                    if !userScrolling { withAnimation(.easeOut(duration: 0.25)) { userScrolling = true } }
                case .idle where userScrolling:
                    resumeTask = Task {
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeInOut(duration: 0.4)) { userScrolling = false }
                    }
                default:
                    break
                }
            }
            .onChange(of: current) { _, index in follow(index, proxy: proxy) }
            .onChange(of: userScrolling) { _, scrolling in
                if !scrolling { follow(current, proxy: proxy) }
            }
            .onAppear { follow(current, proxy: proxy, animated: false) }
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.08),
                    .init(color: .black, location: 0.82),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private func follow(_ index: Int?, proxy: ScrollViewProxy, animated: Bool = true) {
        guard lyrics.isTimed, !userScrolling else { return }
        let target = index ?? lyrics.lines.first?.id
        guard let target else { return }
        withAnimation(animated ? .spring(duration: 0.8, bounce: 0.08) : nil) {
            proxy.scrollTo(target, anchor: UnitPoint(x: 0, y: 0.18))
        }
    }

    @ViewBuilder
    private func lineView(_ line: Lyrics.Line) -> some View {
        let timed = lyrics.isTimed
        let isCurrent = line.id == current
        let distance = abs(line.id - (current ?? -1))
        let sharp = !timed || isCurrent || userScrolling

        VStack(alignment: .leading, spacing: 6) {
            if line.text.isEmpty {
                // Instrumental pause.
                Image(systemName: "ellipsis")
                    .font(.system(size: 28, weight: .heavy))
                    .symbolEffect(.variableColor.iterative, isActive: isCurrent)
                    .padding(.vertical, 4)
            } else {
                Text(line.text)
                    .font(.system(size: timed ? 30 : 22, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let translation = translations?[line.id] {
                Text(translation)
                    .font(.system(size: timed ? 19 : 17, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .multilineTextAlignment(.leading)
        .opacity(!timed || isCurrent ? 1 : (userScrolling ? 0.65 : 0.32))
        .blur(radius: sharp ? 0 : min(Double(distance) * 0.7, 2.5))
        .scaleEffect(!timed || isCurrent ? 1 : 0.97, anchor: .leading)
        .animation(.easeOut(duration: 0.45), value: isCurrent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture {
            if let time = line.time { onSeek(time) }
        }
        .accessibilityAddTraits(line.time == nil ? [] : .isButton)
    }
}
