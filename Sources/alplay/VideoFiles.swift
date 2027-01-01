import Foundation
import UniformTypeIdentifiers

/// Which files alplay plays, and the order they are shown in.
enum VideoFiles {
    /// Endings that macOS has no type for, or takes for something else.
    private static let endings: Set<String> = [
        "264", "265", "3g2", "3gp", "amv", "asf", "avi", "bik", "divx", "dv", "dvr-ms", "evo", "f4v", "flc", "fli",
        "flv", "gxf", "h261", "h263", "h264", "h265", "hevc", "ismv", "ivf", "lrv", "m1v", "m2p", "m2t", "m2ts", "m2v",
        "m4v", "mj2", "mjpeg", "mjpg", "mk3d", "mkv", "mov", "mp2v", "mp4", "mpe", "mpeg", "mpg", "mpg4", "mqv",
        "mxf", "nsv", "nut", "obu", "ogm", "ogv", "ogx", "qt", "rm", "rmvb", "roq", "smk", "trp", "vc1", "viv",
        "vob", "vro", "webm", "wmv", "wtv", "xesc", "y4m",
    ]

    /// Endings that videos share with other files: TypeScript also ends in .ts, and go.mod in .mod.
    /// The first bytes decide.
    private static let ambiguous: Set<String> = ["ts", "mts", "tp", "mod", "tod", "dat", "mpv"]

    private static let soundEndings: Set<String> = [
        "aac", "ac3", "aif", "aifc", "aiff", "amr", "ape", "au", "caf", "dff", "dsf", "dts", "eac3", "flac", "m4a", "m4b", "m4r",
        "mka", "mp1", "mp2", "mp3", "mpc", "oga", "ogg", "opus", "ra", "snd", "spx", "tak", "thd", "tta", "w64", "wav", "wma", "wv",
    ]

    /// Subtitle files that can be dropped on a video.
    static let subtitleEndings: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "idx", "sup", "smi", "sbv", "lrc"]

    /// For the window that opens files.
    static var types: [UTType] {
        [.movie, .video, .audio] + endings.union(ambiguous).union(soundEndings).sorted().compactMap { UTType(filenameExtension: $0) }
    }

    static var subtitleTypes: [UTType] { subtitleEndings.sorted().compactMap { UTType(filenameExtension: $0) } }

    /// Songs and other sound, by the ending.
    static func isSound(_ path: String) -> Bool { soundEndings.contains((path as NSString).pathExtension.lowercased()) }

    /// Videos and music.
    static func isPlayable(_ path: String) -> Bool { isSound(path) || isVideo(path) }

    private static func isVideo(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if ambiguous.contains(ext) { return startsLikeVideo(path) }
        if endings.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    static func isSubtitle(_ path: String) -> Bool {
        subtitleEndings.contains((path as NSString).pathExtension.lowercased())
    }

    /// Transport streams repeat 0x47 every 188 bytes, in camera files after a time of four bytes.
    /// MPEG program streams start with a pack header, those of a Video CD inside a RIFF file.
    private static func startsLikeVideo(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 400).map([UInt8].init), bytes.count > 12 else { return false }
        func repeats(from start: Int, every size: Int) -> Bool {
            bytes.count > start + size && bytes[start] == 0x47 && bytes[start + size] == 0x47
        }
        return repeats(from: 0, every: 188) || repeats(from: 4, every: 192)
            || bytes.starts(with: [0, 0, 1]) && bytes[3] >= 0xb0
            || bytes.starts(with: Array("RIFF".utf8)) && Array(bytes[8..<12]) == Array("CDXA".utf8)
    }

    /// The videos and the music of a folder, sorted like Finder sorts by name.
    static func list(folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder)
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { (folder as NSString).appendingPathComponent($0) }
            .filter { isPlayable($0) }
    }

    /// The files that are not there. A folder that macOS keeps from alplay does not count.
    static func missing(_ paths: [String]) -> Set<String> {
        Set(paths.filter { path in
            var status = stat()
            return lstat(path, &status) != 0 && errno == ENOENT
        })
    }

    enum RenameError: Error { case invalidName, nameTaken }

    /// Renames a file and keeps its extension. Returns the new path.
    static func rename(_ path: String, to name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading dot would hide the file, and Finder shows ":" as "/".
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else { throw RenameError.invalidName }
        let ext = (path as NSString).pathExtension
        let new = (path.folderPath as NSString).appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
        guard new != path else { return path }
        // "a.mp4" and "A.mp4" are one file on most disks, so that change is allowed.
        guard !FileManager.default.fileExists(atPath: new) || isSameFile(path, new) else { throw RenameError.nameTaken }
        try FileManager.default.moveItem(atPath: path, toPath: new)
        return new
    }

    private static func isSameFile(_ a: String, _ b: String) -> Bool {
        let number = { (try? FileManager.default.attributesOfItem(atPath: $0))?[.systemFileNumber] as? Int }
        return a.lowercased() == b.lowercased() && number(a) != nil && number(a) == number(b)
    }

    /// The next (+1) or previous (-1) video. If the current one has left the
    /// list, for example because its star was removed, `anchor` is where it was.
    static func neighbor(of current: String?, in items: [String], anchor: Int, step: Int) -> String? {
        guard !items.isEmpty else { return nil }
        let target: Int
        if let current, let index = items.firstIndex(of: current) {
            target = index + step
        } else {
            target = step > 0 ? anchor + step - 1 : anchor + step
        }
        return items.indices.contains(target) ? items[target] : nil
    }
}

extension URL {
    /// One spelling for every file: "/private/tmp/a.mp4" and "/tmp/a.mp4" are the same.
    var filePath: String { standardizedFileURL.path }
}

extension String {
    var fileName: String { (self as NSString).lastPathComponent }
    var folderPath: String { (self as NSString).deletingLastPathComponent }
}
