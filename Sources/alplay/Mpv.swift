import Foundation
import Mpv

/// One instance of mpv, which reads and decodes the videos. Its functions may be called
/// from any thread.
final class MpvCore: @unchecked Sendable {
    let handle: OpaquePointer

    init?(options: [(String, String)]) {
        guard let handle = mpv_create() else { return nil }
        self.handle = handle
        // alplay decides everything itself: no settings of mpv, no scripts, no keys.
        // A file may not pull in other files on its own.
        let own = [("config", "no"), ("terminal", "no"), ("load-scripts", "no"), ("osc", "no"), ("ytdl", "no"),
                   ("input-default-bindings", "no"), ("vo", "libmpv"), ("idle", "yes"), ("osd-level", "0"),
                   ("audio-display", "no"), ("access-references", "no"), ("resume-playback", "no"),
                   ("load-unsafe-playlists", "no")]
        for (name, value) in own + options {
            // Options that this build of mpv lacks, such as those for scripts, are left out.
            let status = mpv_set_option_string(handle, name, value)
            if status < 0, status != MPV_ERROR_OPTION_NOT_FOUND.rawValue {
                NSLog("alplay: mpv option \(name)=\(value): \(String(cString: mpv_error_string(status)))")
            }
        }
        guard mpv_initialize(handle) >= 0 else {
            mpv_terminate_destroy(handle)
            return nil
        }
    }

    /// Stops and frees mpv. Nothing may be called afterwards.
    func destroy() { mpv_terminate_destroy(handle) }

    // MARK: Commands

    /// Returns at once; a reply with this number follows as an event.
    func send(_ words: [String], reply: UInt64 = 0) {
        withCStrings(words) { _ = mpv_command_async(handle, reply, $0) }
    }

    func set(_ name: String, _ value: String) {
        value.withCString { text in
            var text: UnsafePointer<CChar>? = text
            _ = mpv_set_property_async(handle, 0, name, MPV_FORMAT_STRING, &text)
        }
    }

    private func withCStrings(_ words: [String], _ body: (UnsafeMutablePointer<UnsafePointer<CChar>?>) -> Void) {
        let copies = words.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        var list = copies.map { UnsafePointer<CChar>($0) } + [nil]
        list.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
    }

    // MARK: Properties

    func double(_ name: String) -> Double? {
        var value = 0.0
        return mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    func int(_ name: String) -> Int? {
        var value: Int64 = 0
        return mpv_get_property(handle, name, MPV_FORMAT_INT64, &value) >= 0 ? Int(value) : nil
    }

    func flag(_ name: String) -> Bool {
        var value: CInt = 0
        return mpv_get_property(handle, name, MPV_FORMAT_FLAG, &value) >= 0 && value != 0
    }

    func string(_ name: String) -> String? {
        guard let text = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(text) }
        return String(cString: text)
    }

    func node(_ name: String) -> Any? {
        var value = mpv_node()
        guard mpv_get_property(handle, name, MPV_FORMAT_NODE, &value) >= 0 else { return nil }
        defer { mpv_free_node_contents(&value) }
        return Self.value(of: value)
    }

    /// A value of mpv as String, Bool, Int, Double, [Any] or [String: Any].
    static func value(of node: mpv_node) -> Any? {
        switch node.format {
        case MPV_FORMAT_STRING: return node.u.string.map { String(cString: $0) }
        case MPV_FORMAT_FLAG: return node.u.flag != 0
        case MPV_FORMAT_INT64: return Int(node.u.int64)
        case MPV_FORMAT_DOUBLE: return node.u.double_
        case MPV_FORMAT_NODE_ARRAY:
            guard let list = node.u.list?.pointee else { return [Any]() }
            return (0..<Int(list.num)).compactMap { value(of: list.values[$0]) }
        case MPV_FORMAT_NODE_MAP:
            guard let list = node.u.list?.pointee else { return [String: Any]() }
            var map: [String: Any] = [:]
            for index in 0..<Int(list.num) {
                if let key = list.keys[index] { map[String(cString: key)] = value(of: list.values[index]) }
            }
            return map
        default: return nil
        }
    }
}

/// A video, audio or subtitle track of a file.
struct Track: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case video, audio, sub }

    let id: Int
    let kind: Kind
    let title: String?
    let language: String?
    let codec: String?
    let channels: Int?
    let sampleRate: Int?
    let isExternal: Bool
    let isSelected: Bool
    /// How far the file says it must be turned, clockwise: phones record sideways.
    let degrees: Int

    init?(_ value: Any) {
        guard let map = value as? [String: Any], let id = map["id"] as? Int,
              let kind = (map["type"] as? String).flatMap(Kind.init),
              // The cover of a song is not a video.
              map["albumart"] as? Bool != true else { return nil }
        self.id = id
        self.kind = kind
        title = map["title"] as? String
        language = map["lang"] as? String
        codec = map["codec"] as? String
        channels = map["demux-channel-count"] as? Int
        sampleRate = map["demux-samplerate"] as? Int
        isExternal = map["external"] as? Bool ?? false
        isSelected = map["selected"] as? Bool ?? false
        degrees = map["demux-rotation"] as? Int ?? 0
    }

    static func list(_ node: Any?) -> [Track] { (node as? [Any] ?? []).compactMap(Track.init) }

    /// "Türkçe · Commentary", or the number of the track.
    var name: String {
        let spoken = language.flatMap { $0 == "und" ? nil : Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
        let parts = [spoken.map { $0.prefix(1).localizedUppercase + $0.dropFirst() }, title].compactMap { $0 }.filter { !$0.isEmpty }
        let number = id
        return parts.isEmpty ? String(localized: "Track \(number)") : parts.joined(separator: " · ")
    }
}

enum QuarterTurns {
    /// 0 to 3 quarter turns clockwise.
    static func normal(_ turns: Int) -> Int { (turns % 4 + 4) % 4 }
}

extension Double {
    /// "3:07" or "1:02:45".
    var clock: String {
        let seconds = isFinite ? Int(max(0, self)) : 0
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
