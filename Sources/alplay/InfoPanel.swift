import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What Get Info shows about a video.
struct VideoInfo: Sendable {
    struct Row: Identifiable, Sendable {
        let title: String
        let value: String
        var id: String { title }
    }

    var rows: [Row] = []

    /// Reads the file; it takes a moment, so not on the main thread.
    static func read(_ path: String, turns: Int) -> VideoInfo {
        var info = VideoInfo()
        func add(_ title: String, _ value: String?) {
            if let value, !value.isEmpty { info.rows.append(Row(title: title, value: value)) }
        }
        let ext = (path as NSString).pathExtension
        let facts = VideoReader.facts(path)
        let attributes = (try? FileManager.default.attributesOfItem(atPath: path)) ?? [:]
        let bytes = attributes[.size] as? Int

        add(String(localized: "Folder"), path.folderPath)
        add(String(localized: "Kind"), UTType(filenameExtension: ext)?.localizedDescription ?? ext.uppercased())
        if let facts {
            if facts.duration > 0 { add(String(localized: "Duration"), facts.duration.rounded().clock) }
            if facts.size.width > 0 { add(String(localized: "Dimensions"), "\(Int(facts.size.width)) × \(Int(facts.size.height))") }
            if let rate = facts.framesPerSecond, rate > 0 {
                let rate = rate.formatted(.number.precision(.fractionLength(0...2)))
                add(String(localized: "Frame rate"), String(localized: "\(rate) per second"))
            }
            let range = ["pq": "HDR10", "hlg": "HLG"][facts.gamma ?? ""]
            add(String(localized: "Video"), [facts.videoCodec.map(codec), range].compactMap { $0 }.joined(separator: " · "))
            let audio = facts.tracks.filter { $0.kind == .audio }.map { track in
                ([track.codec.map(codec), channels(track.channels), rate(track.sampleRate)] + [track.language == nil && track.title == nil ? nil : track.name])
                    .compactMap { $0 }.joined(separator: " · ")
            }
            add(String(localized: "Sound"), audio.joined(separator: "\n"))
            add(String(localized: "Subtitles"), facts.tracks.filter { $0.kind == .sub }.map(\.name).joined(separator: "\n"))
        }
        if let bytes { add(String(localized: "File size"), Int64(bytes).formatted(.byteCount(style: .file))) }
        if let bytes, let facts, facts.duration > 1 {
            let rate = Double(bytes) * 8 / facts.duration
            add(String(localized: "Data rate"), rate >= 1_000_000
                ? (rate / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " Mbit/s"
                : (rate / 1000).formatted(.number.precision(.fractionLength(0))) + " kbit/s")
        }
        if turns != 0 { add(String(localized: "Rotation"), rotation(turns)) }

        let metadata = Dictionary((facts?.metadata ?? [:]).map { ($0.key.lowercased(), $0.value) }) { first, _ in first }
        add(String(localized: "Title"), metadata["title"])
        add(String(localized: "Artist"), metadata["artist"] ?? metadata["album_artist"])
        add(String(localized: "Album"), metadata["album"])
        add(String(localized: "Year"), (metadata["date"] ?? metadata["year"]).map { String($0.prefix(4)) })
        let recorded = metadata["com.apple.quicktime.creationdate"] ?? metadata["creation_time"]
        add(String(localized: "Recorded"), recorded.flatMap(date)?.formatted(date: .long, time: .shortened))
        add(String(localized: "Created"), (attributes[.creationDate] as? Date)?.formatted(date: .long, time: .shortened))
        add(String(localized: "Modified"), (attributes[.modificationDate] as? Date)?.formatted(date: .long, time: .shortened))
        let make = metadata["com.apple.quicktime.make"] ?? metadata["make"]
        let model = metadata["com.apple.quicktime.model"] ?? metadata["model"]
        add(String(localized: "Camera"), model.map { model in make.map { model.hasPrefix($0) ? model : "\($0) \(model)" } ?? model } ?? make)
        add(String(localized: "Location"), (metadata["com.apple.quicktime.location.iso6709"] ?? metadata["location"]).flatMap(location))
        return info
    }

    /// The names of FFmpeg as people know them.
    static func codec(_ name: String) -> String {
        let known = ["h264": "H.264", "hevc": "H.265 (HEVC)", "mpeg4": "MPEG-4", "mpeg2video": "MPEG-2", "mpeg1video": "MPEG-1",
                     "prores": "ProRes", "dvvideo": "DV", "msmpeg4v3": "DivX 3", "theora": "Theora", "mjpeg": "Motion JPEG",
                     "alac": "Apple Lossless", "ape": "Monkey's Audio", "wavpack": "WavPack", "vorbis": "Vorbis", "opus": "Opus", "truehd": "TrueHD", "eac3": "Dolby Digital Plus", "ac3": "Dolby Digital"]
        if name.hasPrefix("pcm") { return "PCM" }
        return known[name] ?? name.replacingOccurrences(of: "_", with: " ").uppercased()
    }

    /// "44.1 kHz"
    private static func rate(_ hertz: Int?) -> String? {
        hertz.map { (Double($0) / 1000).formatted(.number.precision(.fractionLength(0...1))) + " kHz" }
    }

    private static func channels(_ count: Int?) -> String? {
        switch count {
        case nil, 0: nil
        case 1: String(localized: "mono")
        case 2: String(localized: "stereo")
        case 6: "5.1"
        case 8: "7.1"
        case let count?: String(localized: "\(count) channels")
        }
    }

    private static func rotation(_ turns: Int) -> String {
        switch QuarterTurns.normal(turns) {
        case 1: String(localized: "90° to the right, in alplay only")
        case 2: String(localized: "180°, in alplay only")
        default: String(localized: "90° to the left, in alplay only")
        }
    }

    /// "2024-07-14T18:22:10.000000Z" or "2024-07-14T21:22:10+0300", as cameras write it.
    /// Cameras without a clock write the year 1904 or 1970, which says nothing.
    static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date.timeIntervalSince1970 > 86400 ? date : nil }
        }
        return nil
    }

    /// "+41.0082+028.9784+039.000/" as "41.00820° N, 28.97840° E".
    static func location(_ text: String) -> String? {
        guard let match = text.firstMatch(of: /^([+-][0-9.]+)([+-][0-9.]+)/),
              let latitude = Double(match.1), let longitude = Double(match.2) else { return nil }
        let degrees = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(5))
        return "\(abs(latitude).formatted(degrees))° \(latitude < 0 ? "S" : "N"), \(abs(longitude).formatted(degrees))° \(longitude < 0 ? "W" : "E")"
    }
}

/// The rows of details, read away from the window.
struct InfoRows: View {
    let path: String
    let turns: Int
    @State private var info: VideoInfo?

    var body: some View {
        Group {
            if let info {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
                    ForEach(info.rows) { row in
                        GridRow {
                            Text(row.title).foregroundStyle(Theme.muted).gridColumnAlignment(.trailing)
                            Text(row.value)
                                .foregroundStyle(Theme.text)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(size: 12))
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
        .task(id: "\(turns)|\(path)") {
            let path = path, turns = turns
            info = await Task.detached(priority: .userInitiated) { VideoInfo.read(path, turns: turns) }.value
        }
    }
}

/// The name of the video over its details.
private struct InfoTitle: View {
    let path: String?
    var size: CGFloat = 17

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "INFO")).font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(Theme.accentText)
            Text(path?.fileName ?? String(localized: "No file"))
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }
}

private struct SmallButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)) }
            .buttonStyle(BarButtonStyle(isOn: false, isBoxed: true, width: 30))
            .focusEffectDisabled()
            .help(help)
            .accessibilityLabel(help)
    }
}

/// The details of a video over the window. Any key but ⌘C, or a click beside it,
/// closes it; the pin keeps the details open at the side instead.
struct InfoPanel: View {
    let path: String
    let turns: Int
    let pin: () -> Void
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .contentShape(.rect)
                .onTapGesture(perform: close)
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                InfoTitle(path: path)
                Spacer(minLength: 4)
                SmallButton(symbol: "sidebar.right", help: String(localized: "Keep open at the side"), action: pin)
                SmallButton(symbol: "xmark", help: String(localized: "Close"), action: close)
            }
            .padding(.bottom, 16)
            InfoRows(path: path, turns: turns)
            Text(String(localized: "Press any key to close; ⌘C copies"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
                .padding(.top, 18)
        }
        .padding(22)
        .frame(width: 440, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.border) }
        .shadow(color: Theme.shadow, radius: 18, y: 8)
        .accessibilityAddTraits(.isModal)
    }
}

/// The details at the right of the window. They follow the video as the keys move on.
struct InfoSidebar: View {
    let model: AppModel

    var body: some View {
        let path = model.subject
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                InfoTitle(path: path, size: 14)
                Spacer(minLength: 4)
                SmallButton(symbol: "xmark", help: String(localized: "Hide Info")) { model.showsInfoSidebar = false }
            }
            .padding(.bottom, 14)
            if let path {
                ScrollView { InfoRows(path: path, turns: model.library.rotation(of: path)) }
                    .scrollIndicators(.never)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(width: 280)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.surface, ignoresSafeAreaEdges: [])
        .overlay(alignment: .leading) { Theme.border.frame(width: 1) }
    }
}
