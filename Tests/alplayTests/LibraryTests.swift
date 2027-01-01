import XCTest
@testable import alplay

@MainActor
final class LibraryTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appending(path: "data/library.json") }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    private func make(_ name: String) throws -> String {
        let url = folder.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url.path
    }

    func testStarsAndLabelsSurviveARestart() throws {
        let a = try make("one/a.mp4"), b = try make("two/b.mkv")
        let library = Library(file: file)
        let red = library.addLabel(name: "Tatil", color: .red)
        let blue = library.addLabel(name: "  ", color: .blue)
        library.toggleStar(a)
        library.toggle(red.id, a)
        library.toggle(red.id, b)
        library.toggle(blue.id, b)
        library.saveNow()

        let again = Library(file: file)
        XCTAssertEqual(again.starred, [a])
        XCTAssertEqual(again.labelled(red.id), [b, a], "videos of different folders, newest first")
        XCTAssertEqual(again.labelled(blue.id), [b])
        XCTAssertEqual(again.labels(of: b), [red, blue])
        XCTAssertEqual(blue.name, LabelColor.blue.title)
    }

    func testDeletingALabelKeepsTheStar() throws {
        let a = try make("a.mp4"), b = try make("b.mp4")
        let library = Library(file: file)
        let red = library.addLabel(name: "R", color: .red)
        library.toggleStar(a)
        library.toggle(red.id, a)
        library.toggle(red.id, b)
        library.deleteLabel(red.id)
        XCTAssertEqual(library.labelled(nil), [])
        XCTAssertEqual(Array(library.entries.keys), [a])
    }

    func testFollowsAMovedFile() async throws {
        let old = try make("a.mp4"), new = folder.appending(path: "sub/b.mp4").path
        let library = Library(file: file)
        library.toggleStar(old)
        try FileManager.default.createDirectory(atPath: folder.appending(path: "sub").path, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: old, toPath: new)
        let moved = await library.followMovedFiles()
        XCTAssertEqual(moved.count, 1)
        XCTAssertEqual(library.starred.map(\.fileName), ["b.mp4"])
    }

    func testKeepsAFileItCannotRead() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: file)
        let library = Library(file: file)
        library.addLabel(name: "R", color: .red)
        library.saveNow()
        let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        XCTAssertEqual(names.count, 2)
    }

    func testListsOnlyVideosInFinderOrder() throws {
        for name in ["10.mkv", "2.MP4", "a.webm", "foto.jpg", "not.txt", ".gizli.mp4", "ş.avi", "kod.ts", "go.mod", "şarkı.MP3", "ses.wav", "nota.mid"] { _ = try make(name) }
        var stream = [UInt8](repeating: 0, count: 400)
        stream[0] = 0x47
        stream[188] = 0x47
        try Data(stream).write(to: folder.appending(path: "tv.ts"))
        let names = try VideoFiles.list(folder: folder.path).map(\.fileName)
        XCTAssertEqual(names.prefix(3), ["2.MP4", "10.mkv", "a.webm"])
        // Where ş goes depends on the language.
        XCTAssertEqual(Set(names.dropFirst(3)), ["ses.wav", "ş.avi", "şarkı.MP3", "tv.ts"],
                       "TypeScript and Go files are not videos")
    }

    func testSorting() {
        let info: [String: ListSort.FileInfo] = [
            "/x/b.mp4": .init(date: Date(timeIntervalSince1970: 3), size: 10),
            "/x/a.mp4": .init(date: Date(timeIntervalSince1970: 1), size: 30),
            "/y/10.mp4": .init(date: Date(timeIntervalSince1970: 2), size: 10),
            "/y/9.mp4": .init(date: Date(timeIntervalSince1970: 4), size: 20),
        ]
        let list = ["/x/b.mp4", "/y/lost.mp4", "/y/10.mp4", "/x/a.mp4", "/y/9.mp4"]
        func sorted(_ key: ListSort.Key, _ ascending: Bool? = nil) -> [String] {
            ListSort(key, ascending: ascending).apply(to: list, info: info).map(\.fileName)
        }
        XCTAssertEqual(sorted(.added), list.map(\.fileName))
        XCTAssertEqual(sorted(.added, true), list.reversed().map(\.fileName))
        XCTAssertEqual(sorted(.name), ["9.mp4", "10.mp4", "a.mp4", "b.mp4", "lost.mp4"])
        XCTAssertEqual(sorted(.date), ["9.mp4", "b.mp4", "10.mp4", "a.mp4", "lost.mp4"])
        XCTAssertEqual(sorted(.date, true), ["a.mp4", "10.mp4", "b.mp4", "9.mp4", "lost.mp4"])
        XCTAssertEqual(sorted(.size), ["a.mp4", "9.mp4", "10.mp4", "b.mp4", "lost.mp4"], "equal sizes go by name")
        for key in ListSort.Key.allCases {
            XCTAssertEqual(ListSort(stored: ListSort(key, ascending: true).stored), ListSort(key, ascending: true))
        }
        XCTAssertNil(ListSort(stored: "nonsense"))
    }

    func testNeighbors() {
        let list = ["a", "b", "c"]
        func go(_ current: String?, _ anchor: Int, _ step: Int) -> String? {
            VideoFiles.neighbor(of: current, in: list, anchor: anchor, step: step)
        }
        XCTAssertEqual(go("a", 0, 1), "b")
        XCTAssertNil(go("a", 0, -1))
        XCTAssertNil(go("c", 2, 1))
        // "x" stood between a and b before it left the list.
        XCTAssertEqual(go("x", 1, 1), "b")
        XCTAssertEqual(go("x", 1, -1), "a")
        XCTAssertNil(VideoFiles.neighbor(of: "a", in: [], anchor: 0, step: 1))
    }

    func testRemembersWhereAVideoWasLeft() throws {
        let a = try make("a.mp4")
        let library = Library(file: file)
        library.setPosition(83, of: a)
        library.saveNow()
        let again = Library(file: file)
        XCTAssertEqual(again.position(of: a), 83)
        again.setPosition(nil, of: a)
        XCTAssertTrue(again.entries.isEmpty)
    }

    func testReadsDatesAndPlacesOfCameras() {
        let date = Date(timeIntervalSince1970: 1_720_981_330)
        XCTAssertEqual(VideoInfo.date("2024-07-14T18:22:10.000000Z"), date)
        XCTAssertEqual(VideoInfo.date("2024-07-14T21:22:10+0300"), date)
        XCTAssertNil(VideoInfo.date("1970-01-01T00:00:00.000000Z"), "a camera without a clock")
        XCTAssertEqual(VideoInfo.location("-33.8568+151.2153+004.000/")?.contains("S,"), true)
        XCTAssertEqual(187.9.clock, "3:07")
        XCTAssertEqual(3765.0.clock, "1:02:45")
    }

    func testAllLabelledVideosGoByTheirNewestLabel() throws {
        let a = try make("a.mp4"), b = try make("b.mp4")
        let library = Library(file: file)
        let red = library.addLabel(name: "R", color: .red), blue = library.addLabel(name: "B", color: .blue)
        library.toggle(red.id, a)
        library.toggle(red.id, b)
        library.toggle(blue.id, a)
        XCTAssertEqual(library.labelled(nil), [a, b])
    }

    /// Every text of the code has a Turkish one; a missing one would show up in English.
    func testEveryTextHasATurkishOne() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let table = try XCTUnwrap(NSDictionary(contentsOf: root.appending(path: "Resources/tr.lproj/Localizable.strings")) as? [String: String])
        let call = try NSRegularExpression(pattern: #"String\(localized: "((?:[^"\\]|\\.)*)""#)
        let value = try NSRegularExpression(pattern: #"\\\(([^)]*)\)"#)
        var count = 0
        for file in try FileManager.default.contentsOfDirectory(at: root.appending(path: "Sources/alplay"), includingPropertiesForKeys: nil) {
            let code = try String(contentsOf: file, encoding: .utf8)
            for match in call.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                let literal = String(code[Range(match.range(at: 1), in: code)!]) as NSString
                var key = ""
                var last = 0
                for part in value.matches(in: literal as String, range: NSRange(location: 0, length: literal.length)) {
                    key += literal.substring(with: NSRange(location: last, length: part.range.location - last))
                    key += ["count", "number"].contains(literal.substring(with: part.range(at: 1))) ? "%lld" : "%@"
                    last = part.range.location + part.range.length
                }
                key += literal.substring(from: last)
                key = key.replacingOccurrences(of: "\\\"", with: "\"")
                XCTAssertNotNil(table[key], "\(file.lastPathComponent): \(key)")
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 100)
    }
}
