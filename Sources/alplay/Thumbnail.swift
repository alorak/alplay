import AppKit
import SwiftUI

/// A video of a list, in the sidebar and in the grid.
struct Thumbnail: View {
    let model: AppModel
    let path: String
    let isCurrent: Bool
    var cell = CGSize(width: 164, height: 122)
    @State private var poster: Poster?
    @State private var isMissing = false
    @State private var isHovered = false

    var body: some View {
        let labels = model.library.labels(of: path)
        let turns = model.library.rotation(of: path)
        let isSelected = model.isBrowsing && model.selection.contains(path)
        Button { click() } label: {
            VStack(spacing: 6) {
                video
                    .frame(width: cell.width - 20, height: cell.height - 38)
                HStack(spacing: 4) {
                    ForEach(labels.prefix(4)) { Circle().fill($0.tint).frame(width: 8, height: 8) }
                    Text(path.fileName)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(isCurrent ? Theme.accentText : Theme.muted)
                .frame(maxWidth: cell.width - 16)
            }
            .padding(8)
            .frame(width: cell.width, height: cell.height)
            .background(isCurrent || isSelected || isHovered ? Theme.accentSoft.opacity(isCurrent || isSelected ? 1 : 0.55) : .clear,
                        in: .rect(cornerRadius: 10))
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 10).stroke(Theme.accentBorder, lineWidth: 2) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(([path] + labels.map(\.name)).joined(separator: "\n"))
        .accessibilityLabel(Self.description(of: path, isStarred: model.library.isStarred(path), labels: labels))
        .accessibilityAddTraits(isCurrent || isSelected ? .isSelected : [])
        .overlay { RightClickArea(model: model, path: path) }
        .task(id: "\(turns)|\(path)") {
            guard let loaded = await VideoReader.poster(path, maxPixel: Int(cell.width - 20) * 2, turns: turns) else {
                if !Task.isCancelled { isMissing = true }
                return
            }
            poster = loaded
            isMissing = false
        }
    }

    /// A click opens the video; in the grid, ⌘ adds it to the selection and ⇧ selects up to it.
    private func click() {
        let keys = NSEvent.modifierFlags
        if model.isBrowsing, keys.contains(.command) { model.toggleSelection(path) }
        else if model.isBrowsing, keys.contains(.shift) { model.extendSelection(to: path) }
        else { model.select(path) }
    }

    @ViewBuilder private var video: some View {
        if let poster, let image = poster.image {
            Image(decorative: image, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay(alignment: .bottomTrailing) { if poster.duration >= 1 { length(poster.duration) } }
                .overlay(alignment: .bottomLeading) { progress(of: poster.duration) }
                .clipShape(.rect(cornerRadius: 3))
                .overlay {
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(isCurrent ? Color(nsColor: NSColor(hex: 0x4c72ef)) : Theme.border, lineWidth: isCurrent ? 2 : 1)
                }
                .overlay(alignment: .topTrailing) { if model.library.isStarred(path) { star } }
                .shadow(color: Theme.shadow, radius: 3, y: 2)
        } else if let poster {
            Canvas { context, size in
                let bars = SoundMark.path(SoundReader.bars(Int(size.width / 5), of: poster.levels), in: size, thickness: 2.5)
                context.fill(bars, with: .color(Theme.accentText))
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .background(isCurrent ? Theme.surface : Theme.surface3, in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(isCurrent ? Color(nsColor: NSColor(hex: 0x4c72ef)) : Theme.border, lineWidth: isCurrent ? 2 : 1) }
            .overlay(alignment: .bottomTrailing) { if poster.duration >= 1 { length(poster.duration) } }
            .overlay(alignment: .topTrailing) { if model.library.isStarred(path) { star } }
        } else {
            RoundedRectangle(cornerRadius: 3).fill(Theme.surface3)
                .overlay {
                    if isMissing { Image(systemName: "film").font(.system(size: 22)).foregroundStyle(Theme.faint) }
                }
                .overlay(alignment: .topTrailing) { if model.library.isStarred(path) { star } }
        }
    }

    /// What VoiceOver says: the name, the star and the names of the labels.
    static func description(of path: String, isStarred: Bool, labels: [VideoLabel]) -> String {
        var parts = [path.fileName]
        if isStarred { parts.append(String(localized: "menu.starred", defaultValue: "Starred")) }
        if !labels.isEmpty {
            let names = labels.map(\.name).formatted(.list(type: .and))
            parts.append(String(localized: "Labels: \(names)"))
        }
        return parts.joined(separator: ", ")
    }

    private func length(_ duration: Double) -> some View {
        Text(duration.rounded().clock)
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.66), in: .rect(cornerRadius: 4))
            .padding(4)
    }

    /// How far it was watched.
    @ViewBuilder private func progress(of duration: Double) -> some View {
        if let position = model.library.position(of: path), duration > 0 {
            GeometryReader { space in
                Theme.accent.frame(width: space.size.width * min(1, position / duration))
            }
            .frame(height: 3)
        }
    }

    private var star: some View {
        // The yellow of the star button in the top bar, with a dark star that stands out on it.
        Image(systemName: "star.fill")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(Color(nsColor: NSColor(hex: 0x3d2a00)))
            .frame(width: 19, height: 19)
            .background(Theme.star, in: .rect(cornerRadius: 6))
            .padding(4)
    }
}
