import XCTest
@testable import alplay

/// Small videos in many formats: red at the top left, green at the top right, blue and white below.
@MainActor
final class FormatTests: XCTestCase {
    static let folder = Bundle.module.resourceURL!.appending(path: "Fixtures/formats")

    private static func videos() throws -> [String] {
        try VideoFiles.list(folder: folder.path).filter { $0.fileName != "sound.mp4" }
    }

    func testEveryFormatHasAThumbnail() async throws {
        let videos = try Self.videos()
        XCTAssertEqual(videos.count, 19)
        for path in videos {
            let found = await VideoReader.poster(path, maxPixel: 288)
            let poster = try XCTUnwrap(found, path.fileName)
            XCTAssertGreaterThan(poster.duration, 0.9, path.fileName)
            let turned = path.fileName == "turned.mp4"
            let image = try XCTUnwrap(poster.image, path.fileName)
            XCTAssertEqual(image.width > image.height, !turned, path.fileName)
            // The phone was held so that the right side is up.
            let corners = turned ? ["green", "white", "red", "blue"] : ["red", "green", "blue", "white"]
            XCTAssertEqual(try Self.corners(of: image), corners, path.fileName)
        }
        let first = await VideoReader.poster(videos[0], maxPixel: 288, turns: 1)
        XCTAssertEqual(try Self.corners(of: XCTUnwrap(first?.image)), ["blue", "red", "white", "green"], "turned to the right in alplay")
        let sound = await VideoReader.poster(Self.folder.appending(path: "sound.mp4").path, maxPixel: 288)
        XCTAssertNil(sound?.image)
        XCTAssertGreaterThan(sound?.levels.max() ?? 0, 0.9, "a video file with sound alone gets the bars of a song")
    }

    func testEveryFormatPlays() async throws {
        let player = Player(), layer = VideoLayer(core: player.core)
        defer { layer.disconnect(); player.shutDown() }
        layer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        var results: [Bool] = []
        player.onLoad = { results.append($0) }
        for path in try Self.videos() {
            results = []
            player.load(path, at: nil, turns: 0)
            try await until("\(path.fileName) opens") { results == [true] && player.size != nil }
            try await until("\(path.fileName) plays") { player.position > 0.2 || player.isEnded }
            XCTAssertGreaterThan(player.duration, 0.9, path.fileName)
            let size = try XCTUnwrap(player.size)
            XCTAssertEqual(size.width > size.height, path.fileName != "turned.mp4", "\(path.fileName): \(size)")
        }
        results = []
        player.load(Self.folder.appending(path: "sound.mp4").path, at: nil, turns: 0)
        try await until("sound alone opens") { results == [true] && !player.tracks.isEmpty }
        XCTAssertNil(player.size)
        XCTAssertTrue(player.isSoundOnly)
    }

    /// Eight seconds: silence, loud, silence, half as loud.
    func testEverySoundFormatHasItsBarsAndPlays() async throws {
        let folder = Self.folder.deletingLastPathComponent().appending(path: "music")
        let songs = try VideoFiles.list(folder: folder.path).filter { $0.fileName != "01 ritim.mp3" }
        XCTAssertEqual(songs.count, 12)
        let player = Player(), layer = VideoLayer(core: player.core)
        defer { layer.disconnect(); player.shutDown() }
        player.setVolume(0)
        for path in songs {
            let name = path.fileName
            let found = await VideoReader.poster(path, maxPixel: 288)
            let poster = try XCTUnwrap(found, name)
            XCTAssertNil(poster.image, "\(name): the cover is not shown")
            XCTAssertEqual(poster.duration, 8, accuracy: name.hasSuffix(".aac") ? 3 : 0.3, name)
            // Without an index, the length of raw AAC is a guess from its data rate, and the bars with it.
            guard !name.hasSuffix(".aac") else { continue }
            let bars = SoundReader.bars(16, of: poster.levels)
            for (index, expected) in [(1, 0), (6, 1), (9, 0), (14, 0.57)] as [(Int, Float)] {
                XCTAssertEqual(bars[index], expected, accuracy: 0.2, "\(name), bar \(index): \(bars)")
            }
            player.load(path, at: nil, turns: 0)
            try await until("\(name) plays") { player.isSoundOnly && player.position > 0.3 }
            XCTAssertNil(player.size, name)
        }
    }

    func testReadsTheDurationsForSorting() throws {
        let videos = try Self.videos()
        let info = ListSort.info(of: videos, durations: true)
        XCTAssertEqual(info.values.count { $0.duration != nil }, videos.count)
        XCTAssertNil(ListSort.info(of: videos).first?.value.duration, "read only when asked")
        XCTAssertEqual(ListSort.info(of: [videos[0]], known: info)[videos[0]]?.duration, info[videos[0]]?.duration)
        let sorted = ListSort(.duration, ascending: true).apply(to: videos, info: info)
        XCTAssertLessThan(try XCTUnwrap(info[sorted.first!]?.duration), 1.2)
        XCTAssertGreaterThan(try XCTUnwrap(info[sorted.last!]?.duration), 2.9)
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out: \(what)")
    }

    /// The colours in the middle of each quarter: top left, top right, bottom left, bottom right.
    static func corners(of image: CGImage) throws -> [String] {
        let bitmap = NSBitmapImageRep(cgImage: image)
        return try [(1, 1), (3, 1), (1, 3), (3, 3)].map { x, y in
            let color = try XCTUnwrap(bitmap.colorAt(x: image.width * x / 4, y: image.height * y / 4))
            return name(of: color)
        }
    }

    static func name(of color: NSColor) -> String {
        let parts = [color.redComponent, color.greenComponent, color.blueComponent]
        if parts.min()! > 0.7 { return "white" }
        if parts.max()! < 0.2 { return "black" }
        return ["red", "green", "blue"][parts.firstIndex(of: parts.max()!)!]
    }
}
