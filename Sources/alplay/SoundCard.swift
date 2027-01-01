import SwiftUI

/// A song in place of a video: bars that show how loud it is from start to end, and the controls.
/// What was played is bright; a click or a drag on the bars goes to another place.
struct SoundCard: View {
    let model: AppModel
    let path: String
    @State private var levels: [Float] = []
    @State private var title: String?
    @State private var details = ""
    private var player: Player { model.player }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title ?? (path.fileName as NSString).deletingPathExtension)
                .font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
            Text(details.isEmpty ? " " : details).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1).padding(.top, 3)
            Waveform(player: player, levels: levels).frame(height: 120).padding(.top, 20)
            HStack {
                Text((player.scrubbed ?? player.position).clock)
                Spacer()
                Text(player.duration.rounded().clock)
            }
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .foregroundStyle(Theme.muted)
            .padding(.top, 8)
            ViewThatFits(in: .horizontal) {
                controls(isWide: true)
                controls(isWide: false)
                middle
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
        }
        .padding(24)
        .frame(maxWidth: 780)
        .background { RoundedRectangle(cornerRadius: 16).fill(Theme.surface).shadow(color: Theme.shadow, radius: 10, y: 4) }
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(Theme.border) }
        .contentShape(.rect)
        .onHover { model.isOverControls = $0 }
        .disabled(!player.isLoaded)
        .task(id: path) { await readTitle() }
        .task(id: "\(player.duration)|\(path)") {
            guard player.duration > 0 else { return levels = [] }
            for await levels in SoundReader.levels(path, duration: player.duration) { self.levels = levels }
        }
    }

    private func readTitle() async {
        title = nil
        details = ""
        let path = path
        guard let facts = await VideoReader.run({ VideoReader.facts(path) }), !Task.isCancelled else { return }
        title = facts.text("title")
        details = [facts.text("artist") ?? facts.text("album_artist"), facts.text("album")].compactMap { $0 }.joined(separator: " · ")
    }

    private func controls(isWide: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                VolumeControl(player: player, isWide: isWide)
                SpeedMenu(player: player)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            middle
            HStack(spacing: 6) {
                IconButton(symbol: "arrow.counterclockwise", help: String(localized: "From the start (Home)")) {
                    player.seek(to: 0)
                    player.play()
                }
                FullScreenButton(model: model)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minWidth: isWide ? 440 : 290)
    }

    private var middle: some View {
        HStack(spacing: 14) {
            IconButton(symbol: "backward.fill", help: String(localized: "10 seconds back")) { player.seek(by: -10) }
            Button { player.togglePlaying() } label: {
                Image(systemName: player.isPlaying && !player.isEnded ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(Theme.accent, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help(player.isPlaying ? String(localized: "Pause (Space)") : String(localized: "Play (Space)"))
            .accessibilityLabel(player.isPlaying ? String(localized: "Pause") : String(localized: "Play"))
            IconButton(symbol: "forward.fill", help: String(localized: "10 seconds on")) { player.seek(by: 10) }
        }
        .fixedSize()
    }
}

private struct Waveform: View {
    let player: Player
    let levels: [Float]
    @State private var hovered: CGFloat?

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !player.isPlaying || player.isEnded)) { _ in
                // Read here as well, so that it also moves while paused.
                let time = player.scrubbed ?? (player.isPlaying ? player.now : player.position)
                let part = player.duration > 0 ? min(1, max(0, time / player.duration)) : 0
                Canvas { context, size in draw(context, size, part) }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { player.scrub(to: self.time(at: $0.location.x, width)) }
                .onEnded { _ in player.endScrubbing() })
            .onContinuousHover { phase in
                if case .active(let place) = phase { hovered = place.x } else { hovered = nil }
            }
            .overlay(alignment: .topLeading) {
                if let hovered, player.duration > 0 { TimeTip(time: self.time(at: hovered, width), x: hovered, width: width, y: -14) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Position"))
        .accessibilityValue(player.position.clock)
        .accessibilityAdjustableAction { player.seek(by: $0 == .increment ? 10 : -10) }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ part: Double) {
        let bars = SoundMark.path(SoundReader.bars(Int(size.width / 8), of: levels), in: size, thickness: 4)
        let place = size.width * part
        context.fill(bars, with: .color(Theme.soundRest))
        var played = context
        played.clip(to: Path(CGRect(x: 0, y: 0, width: place, height: size.height)))
        played.fill(bars, with: .color(Theme.accentText))
        let line = CGRect(x: min(size.width - 2, max(0, place - 1)), y: 0, width: 2, height: size.height)
        context.fill(Path(roundedRect: line, cornerRadius: 1), with: .color(Theme.text))
    }

    private func time(at x: CGFloat, _ width: CGFloat) -> Double {
        width > 0 ? player.duration * Double(min(1, max(0, x / width))) : 0
    }
}

/// The bars, around the middle. Silence leaves dots.
enum SoundMark {
    static func path(_ bars: [Float], in size: CGSize, thickness: CGFloat) -> Path {
        var path = Path()
        guard !bars.isEmpty else { return path }
        let step = size.width / CGFloat(bars.count)
        for (index, level) in bars.enumerated() {
            let height = max(thickness, size.height * 0.94 * CGFloat(level))
            path.addRoundedRect(in: CGRect(x: CGFloat(index) * step + (step - thickness) / 2, y: (size.height - height) / 2,
                                           width: thickness, height: height),
                                cornerSize: CGSize(width: thickness / 2, height: thickness / 2))
        }
        return path
    }
}
