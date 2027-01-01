import SwiftUI

/// Under the video: where it is, play and pause, sound, subtitles and speed.
/// In full screen it floats over the video while the mouse moves.
struct PlayerBar: View {
    @Bindable var model: AppModel
    private var player: Player { model.player }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 10) {
                time(player.scrubbed ?? player.position)
                Scrubber(player: player)
                time(player.duration.rounded())
            }
            ViewThatFits(in: .horizontal) {
                buttons(isWide: true)
                buttons(isWide: false)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 9)
        .disabled(!player.isLoaded)
        .background(Theme.surface, ignoresSafeAreaEdges: [])
    }

    private func time(_ seconds: Double) -> some View {
        Text(seconds.clock)
            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(Theme.muted)
            .fixedSize()
    }

    private func buttons(isWide: Bool) -> some View {
        HStack(spacing: 6) {
            IconButton(symbol: player.isEnded ? "arrow.counterclockwise" : player.isPlaying ? "pause.fill" : "play.fill", isBoxed: true,
                       help: player.isEnded ? String(localized: "Play again (Space)")
                           : player.isPlaying ? String(localized: "Pause (Space)") : String(localized: "Play (Space)")) { player.togglePlaying() }
            IconButton(symbol: "gobackward.10", help: String(localized: "10 seconds back")) { player.seek(by: -10) }
            IconButton(symbol: "goforward.10", help: String(localized: "10 seconds on")) { player.seek(by: 10) }
            VolumeControl(player: player, isWide: isWide)
            Spacer(minLength: 6)
            subtitles
            if player.tracks(.audio).count > 1 { audio }
            SpeedMenu(player: player)
            FullScreenButton(model: model)
        }
    }

    // MARK: Menus

    private var subtitles: some View {
        let tracks = player.tracks(.sub), isOn = tracks.contains(where: \.isSelected)
        return menu("captions.bubble", isOn: isOn, help: String(localized: "Subtitles (C)")) {
            Picker(String(localized: "Subtitles"), selection: Binding { tracks.first(where: \.isSelected)?.id } set: { player.choose(.sub, $0) }) {
                Text(String(localized: "Off")).tag(Int?.none)
                ForEach(tracks) { Text($0.name).tag(Int?.some($0.id)) }
            }
            .pickerStyle(.inline)
            Button(String(localized: "Add Subtitle File…")) { model.chooseSubtitles() }
        }
    }

    private var audio: some View {
        let tracks = player.tracks(.audio)
        return menu("waveform", isOn: false, help: String(localized: "Audio track")) {
            Picker(String(localized: "Audio track"), selection: Binding { tracks.first(where: \.isSelected)?.id } set: { player.choose(.audio, $0) }) {
                ForEach(tracks) { Text($0.name).tag(Int?.some($0.id)) }
            }
            .pickerStyle(.inline)
        }
    }

    private func menu(_ symbol: String, isOn: Bool, help: String, @ViewBuilder _ content: () -> some View) -> some View {
        Menu(content: content) { Image(systemName: symbol).font(.system(size: 15, weight: .medium)) }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(BarButtonStyle(isOn: isOn, isBoxed: true, width: 34))
            .fixedSize()
            .help(help)
            .accessibilityLabel(help)
    }
}

struct FullScreenButton: View {
    let model: AppModel

    var body: some View {
        IconButton(symbol: model.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", isBoxed: true,
                   help: model.isFullScreen ? String(localized: "Leave full screen (Esc)") : String(localized: "Full screen (double-click or F)")) {
            model.toggleFullScreen()
        }
    }
}

struct VolumeControl: View {
    let player: Player
    let isWide: Bool

    var body: some View {
        HStack(spacing: 2) {
            IconButton(symbol: speaker, help: player.isMuted ? String(localized: "Sound on (M)") : String(localized: "Mute (M)")) { player.toggleMute() }
            if isWide { VolumeSlider(player: player).frame(width: 76) }
        }
    }

    private var speaker: String {
        if player.isMuted || player.volume == 0 { return "speaker.slash.fill" }
        return player.volume < 34 ? "speaker.wave.1.fill" : player.volume < 67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

struct SpeedMenu: View {
    let player: Player

    var body: some View {
        Menu {
            Picker(String(localized: "Speed"), selection: Binding { player.speed } set: { player.setSpeed($0) }) {
                ForEach(Player.speeds, id: \.self) { Text(Self.name($0)) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(Self.name(player.speed)).font(.system(size: 12, weight: .semibold).monospacedDigit())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(BarButtonStyle(isOn: player.speed != 1, isBoxed: true, width: 54))
        .fixedSize()
        .help(String(localized: "Speed"))
    }

    /// "1,5×" in Turkish, "1.5×" in English.
    static func name(_ speed: Double) -> String { speed.formatted(.number.precision(.fractionLength(0...2))) + "×" }
}

/// The line of time. The knob can be dragged; over the line, the time under the mouse is shown.
private struct Scrubber: View {
    let player: Player
    @State private var hovered: CGFloat?

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            let part = player.duration > 0 ? min(1, max(0, (player.scrubbed ?? player.position) / player.duration)) : 0
            let isLit = hovered != nil || player.scrubbed != nil
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.count).frame(height: isLit ? 6 : 4)
                Capsule().fill(Theme.accent).frame(width: max(0, width * part), height: isLit ? 6 : 4)
                Circle().fill(.white)
                    .overlay { Circle().stroke(Theme.accent, lineWidth: 3) }
                    .frame(width: 13, height: 13)
                    .offset(x: (width - 13) * part)
                    .opacity(player.duration > 0 ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { player.scrub(to: time(at: $0.location.x, width)) }
                .onEnded { _ in player.endScrubbing() })
            .onContinuousHover { phase in
                if case .active(let place) = phase { hovered = place.x } else { hovered = nil }
            }
            .overlay(alignment: .topLeading) {
                if let hovered, player.duration > 0 {
                    TimeTip(time: time(at: hovered, width), x: hovered, width: width, y: -25)
                }
            }
        }
        .frame(height: 18)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Position"))
        .accessibilityValue(player.position.clock)
        .accessibilityAdjustableAction { player.seek(by: $0 == .increment ? 10 : -10) }
    }

    private func time(at x: CGFloat, _ width: CGFloat) -> Double {
        width > 0 ? player.duration * Double(min(1, max(0, x / width))) : 0
    }
}

/// The time under the mouse.
struct TimeTip: View {
    let time: Double
    let x: CGFloat
    let width: CGFloat
    let y: CGFloat

    var body: some View {
        Text(time.clock)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Color(nsColor: Theme.dynamic(0x263450, 0x35435c)), in: .rect(cornerRadius: 6))
            .fixedSize()
            .frame(width: 0)
            .offset(x: min(width - 24, max(24, x)), y: y)
            .allowsHitTesting(false)
    }
}

private struct VolumeSlider: View {
    let player: Player

    var body: some View {
        GeometryReader { space in
            let width = space.size.width, part = player.isMuted ? 0 : player.volume / 100
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.count).frame(height: 4)
                Capsule().fill(Theme.text2).frame(width: width * part, height: 4)
                Circle().fill(Theme.text2).frame(width: 10, height: 10).offset(x: (width - 10) * part)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { player.setVolume(Double($0.location.x / max(1, width)) * 100) })
        }
        .frame(height: 34)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Volume"))
        .accessibilityValue("\(Int(player.volume))")
        .accessibilityAdjustableAction { player.setVolume(player.volume + ($0 == .increment ? 10 : -10)) }
    }
}
