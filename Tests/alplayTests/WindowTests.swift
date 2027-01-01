import AppKit
import XCTest
@testable import alplay

/// Drives the real window with keys and clicks. With ALPLAY_SNAPSHOTS=<folder>
/// it also saves what the window looks like at each step.
@MainActor
final class WindowTests: XCTestCase {
    private var folder: URL!
    private var delegate: AppDelegate!
    private var model: AppModel { delegate.model }
    private var player: Player { model.player }
    private var window: NSWindow { delegate.window }
    private var videos: [String] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let source = Bundle.module.resourceURL!.appending(path: "Fixtures/scenes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: folder.appending(path: "Tatil"))
        try FileManager.default.createDirectory(at: folder.appending(path: "Diğer"), withIntermediateDirectories: true)
        videos = try VideoFiles.list(folder: folder.appending(path: "Tatil").path)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        for key in ["sort.folder", "sort.marked", "info.sidebar", "grid.size", "volume", "plays.next"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        delegate = AppDelegate(library: Library(file: folder.appending(path: "library.json")))
        delegate.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        model.showsSidebar = true
        player.setVolume(0)
        window.setFrameAutosaveName("")
        // Only the key window of the active app gets all clicks.
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<50 where !window.isKeyWindow { pump(); try await Task.sleep(for: .milliseconds(20)) }
        // After showing it, so that a small screen does not make it narrower. It can still be lower.
        window.setContentSize(NSSize(width: 1180, height: 720))
    }

    override func tearDown() async throws {
        window.orderOut(nil)
        model.library.saveNow()
        model.canvas.shutDown()
        try FileManager.default.removeItem(at: folder)
    }

    func testPlaysWalksStarsAndLabels() async throws {
        try await snapshot("0-welcome")
        try await open(videos[1])
        XCTAssertEqual(model.folderItems, videos)
        XCTAssertTrue(player.isPlaying)
        let before = model.canvas.video.drawings
        try await until { self.player.position > 0.5 && self.model.canvas.video.drawings > before + 3 }

        type(" ")
        XCTAssertFalse(player.isPlaying)
        try await Task.sleep(for: .milliseconds(300))
        let still = player.position
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(player.position, still, "paused")
        key(.rightArrow)
        try await until { abs(self.player.position - still - 5) < 0.3 }
        key(.leftArrow)
        try await until { abs(self.player.position - still) < 0.3 }

        type("s")
        XCTAssertEqual(model.library.starred, [videos[1]])
        let red = model.library.addLabel(name: "Tatil", color: .red), green = model.library.addLabel(name: "Kurgulanacak", color: .green)
        type("1"); type("2")
        XCTAssertEqual(model.library.labels(of: videos[1]), [red, green])
        for path in videos { if !model.library.has(red.id, path) { model.library.toggle(red.id, path) } }
        player.seek(to: 8)
        try await until { abs(self.player.position - 8) < 0.2 }
        try await snapshot("1-folder")

        key(.downArrow)
        XCTAssertEqual(model.current, videos[2])
        try await until { self.player.isLoaded && self.player.position > 0.3 }
        key(.downArrow); key(.downArrow)
        XCTAssertEqual(model.current, videos[3], "stops at the end")
        try await until { self.player.size == CGSize(width: 360, height: 640) }
        player.seek(to: 12)
        try await snapshot("2-upright")

        model.openLabel(red.id)
        XCTAssertTrue(model.isBrowsing)
        XCTAssertEqual(model.items.count, 4)
        try await Task.sleep(for: .milliseconds(300))
        let covered = player.position
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(player.position, covered, accuracy: 0.05, "waits behind the list")
        try await snapshot("3-label")
        model.toggleBrowsing()
        try await until { self.player.position > covered + 0.2 }
    }

    /// By default the video is at the right of the sidebar; a double-click fills the screen, another one brings it back.
    func testDoubleClickChangesToFullScreenAndBack() async throws {
        try await open(videos[0])
        let canvas = model.canvas
        XCTAssertEqual(canvas.convert(canvas.bounds, to: nil).minX, 208, accuracy: 1, "right of the sidebar")
        XCTAssertLessThan(canvas.video.frame.width, canvas.bounds.width)
        XCTAssertEqual(canvas.video.frame.width / canvas.video.frame.height, 640 / 360, accuracy: 0.01)
        XCTAssertEqual(canvas.video.frame.midX, canvas.bounds.midX, accuracy: 1)

        try await Task.sleep(for: .milliseconds(400))
        let middle = canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
        var changes = 0
        canvas.onDoubleClick = { changes += 1 }
        click(middle.x, middle.y, count: 1)
        click(middle.x, middle.y, count: 2)
        XCTAssertEqual(changes, 1)
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.2))
        XCTAssertTrue(player.isPlaying, "a double-click does not pause")
        click(middle.x, middle.y, count: 1)
        try await until { !self.player.isPlaying }
        player.play()

        delegate.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
        try await until { canvas.frame.size == self.window.contentView!.frame.size && canvas.video.frame == canvas.bounds }
        XCTAssertTrue(model.showsControls)
        try await snapshot("4-fullscreen")
        model.pointerMoved()
        try await until { !self.model.showsControls }
        try await snapshot("5-fullscreen-quiet")
        canvas.onPointer()
        XCTAssertTrue(model.showsControls)
        delegate.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification))
        try await until { canvas.frame.width < self.window.frame.width && canvas.video.frame.width < canvas.bounds.width }
    }

    func testSubtitlesSpeedAndSound() async throws {
        try await open(videos[1])
        try await until { self.player.tracks(.sub).count == 1 }
        let track = try XCTUnwrap(player.tracks(.sub).first)
        XCTAssertTrue(track.isExternal, "the file next to the video")
        if !track.isSelected { type("c") }
        try await until { self.player.tracks(.sub).first?.isSelected == true }
        type("c")
        try await until { self.player.tracks(.sub).first?.isSelected == false }
        player.choose(.sub, track.id)
        player.seek(to: 10)
        try await until { self.player.tracks(.sub).first?.isSelected == true }
        try await snapshot("6-subtitles")

        player.setSpeed(3)
        let start = player.position, clock = Date.now
        try await until { self.player.position > start + 3 }
        XCTAssertLessThan(Date.now.timeIntervalSince(clock), 2.5)
        player.setVolume(40)
        type("m")
        XCTAssertTrue(player.isMuted)
        type("+")
        XCTAssertEqual(player.volume, 45)
        XCTAssertFalse(player.isMuted, "louder also turns the sound on")
    }

    func testGoesOnWhereItWasLeft() async throws {
        try await open(videos[0])
        player.seek(to: 12)
        try await until { self.player.position > 12.2 }
        model.step(1)
        XCTAssertEqual(try XCTUnwrap(model.library.position(of: videos[0])), 12, accuracy: 1)
        try await until { self.player.isLoaded && self.player.position < 5 && self.player.position > 0.2 }
        model.step(-1)
        try await until { self.player.isLoaded && self.player.position > 11 }

        // At the end it stays on the last frame; the space key starts again.
        player.seek(to: 23.5)
        try await until { self.player.isEnded }
        XCTAssertEqual(model.current, videos[0])
        type(" ")
        try await until { !self.player.isEnded && self.player.position < 3 && self.player.position > 0.2 }
        model.playsNext = true
        player.seek(to: 23.5)
        try await until { self.model.current == self.videos[1] && self.player.isLoaded }
        XCTAssertNil(model.library.position(of: videos[0]), "seen to the end")
    }

    func testTurnsRenamesAndTrashesWhilePlaying() async throws {
        try await open(videos[0])
        XCTAssertTrue(command("r"))
        try await until { self.player.size == CGSize(width: 360, height: 640) }
        XCTAssertEqual(model.library.rotation(of: videos[0]), 1)
        try await snapshot("7-turned")
        model.step(1)
        try await until { self.player.size == CGSize(width: 640, height: 360) }
        model.step(-1)
        try await until { self.player.size == CGSize(width: 360, height: 640) }

        player.seek(to: 11)
        try await until { self.player.position > 11.1 }
        model.rename(videos[0], to: "00 deniz")
        XCTAssertEqual(model.current?.fileName, "00 deniz.mp4")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(player.position, 11, "plays on with its new name")

        let renamed = try XCTUnwrap(model.current)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(command("\u{7f}", code: 51))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamed))
        XCTAssertEqual(model.current, videos[1])
        XCTAssertNil(model.library.position(of: renamed), "nothing is kept for a file in the Trash")
        try await Task.sleep(for: .milliseconds(50))
        model.undo.undo()
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed))
        XCTAssertEqual(model.library.rotation(of: renamed), 1)
        try await until { self.player.isLoaded && self.player.position > 10 }
    }

    func testBrokenFilesAndQuickChanges() async throws {
        let broken = folder.appending(path: "Tatil/05 bozuk.mp4").path
        try Data("broken".utf8).write(to: URL(fileURLWithPath: broken))
        try await open(videos[0])
        model.select(broken)
        try await until { self.model.isUnreadable }
        XCTAssertTrue(model.canvas.video.isHidden, "the last video is gone")
        try await snapshot("8-broken")
        // Faster than the files open: the last one counts.
        for path in [videos[2], broken, videos[1], videos[0], videos[3]] { model.select(path) }
        try await until { self.player.isLoaded && self.player.size == CGSize(width: 360, height: 640) }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(model.isUnreadable)
        XCTAssertEqual(model.current, videos[3])
        XCTAssertTrue(player.isLoaded)
    }

    func testInfoAndClicks() async throws {
        if #unavailable(macOS 27) { window.toolbar = nil }
        try await open(videos[1])
        let rows = VideoInfo.read(videos[1], turns: 1).rows
        XCTAssertTrue(rows.contains { $0.value == "640 × 360" }, "\(rows)")
        XCTAssertTrue(rows.contains { $0.value == "0:24" }, "\(rows)")
        XCTAssertTrue(rows.contains { $0.title == "Rotation" })
        XCTAssertTrue(command("i"))
        XCTAssertEqual(model.infoPath, videos[1])
        try await snapshot("9-info")
        type("s")
        XCTAssertNil(model.infoPath)
        XCTAssertEqual(model.library.starred, [], "the key only closed the details")

        try await Task.sleep(for: .milliseconds(400))
        // The first button under the video plays and pauses; the line above it moves.
        click(208 + 14 + 17, 9 + 17)
        XCTAssertFalse(player.isPlaying)
        let line = (208 + window.frame.width) / 2
        mouse(.leftMouseDown, line, 9 + 34 + 5 + 9)
        try await Task.sleep(for: .milliseconds(60))
        mouse(.leftMouseDragged, line + 1, 9 + 34 + 5 + 9)
        try await Task.sleep(for: .milliseconds(60))
        mouse(.leftMouseUp, line + 1, 9 + 34 + 5 + 9)
        try await until { abs(self.player.position - 12) < 1 }
        // The first thumbnail of the sidebar.
        try await Task.sleep(for: .milliseconds(300))
        click(104, window.frame.height - 52 - 58 - 38 - 8 - 60)
        XCTAssertEqual(model.current, videos[0])
        try await until { self.player.isLoaded }
        // The button at the top right hides the sidebar.
        click(window.frame.width - 14 - 17, window.frame.height - 26)
        XCTAssertFalse(model.showsSidebar)
        try await snapshot("10-no-sidebar")
        window.setContentSize(window.minSize)
        model.showsSidebar = true
        model.showsInfoSidebar = false
        try await snapshot("11-smallest")
    }

    /// A song shows its bars instead of a video. A click on them goes there.
    func testASongShowsItsBars() async throws {
        let source = Bundle.module.resourceURL!.appending(path: "Fixtures/music")
        try FileManager.default.copyItem(at: source, to: folder.appending(path: "Müzik"))
        let songs = try VideoFiles.list(folder: folder.appending(path: "Müzik").path)
        try await open(videos[0])
        model.open([URL(fileURLWithPath: songs[0])])
        try await until { self.player.isSoundOnly && self.player.position > 0.3 }
        XCTAssertTrue(model.showsSound)
        XCTAssertTrue(model.canvas.video.isHidden, "no cover and no last video")
        player.pause()
        try await Task.sleep(for: .seconds(1))
        // The card is in the middle; its bars are a little above it.
        let canvas = model.canvas.convert(model.canvas.bounds, to: nil)
        let width = min(780, canvas.width - 128) - 48, left = canvas.midX - width / 2
        let y = canvas.midY + 25
        for (kind, part) in [(NSEvent.EventType.leftMouseDown, 0.3), (.leftMouseDragged, 0.5), (.leftMouseUp, 0.5)] {
            mouse(kind, left + width * part, y)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await until { abs(self.player.position - self.player.duration / 2) < 0.6 }
        try await snapshot("20-song")
        model.browse()
        try await snapshot("21-songs")
        model.toggleBrowsing()
        delegate.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
        try await snapshot("22-song-fullscreen")
        delegate.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification))
        player.seek(to: 30)
        model.select(videos[1])
        XCTAssertNil(model.library.position(of: songs[0]), "a song starts from its beginning")
        try await until { self.player.size != nil && !self.model.showsSound && !self.model.canvas.video.isHidden }
        window.setContentSize(window.minSize)
        model.select(songs[0])
        try await until { self.model.showsSound && self.player.isLoaded }
        try await snapshot("23-song-small")
    }

    // MARK: Helpers

    /// Hands on what macOS sent, such as that the app is active now: a test has no event loop.
    private func pump() {
        while let event = NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
    }

    private func open(_ path: String, line: UInt = #line) async throws {
        model.open([URL(fileURLWithPath: path)])
        try await until({ self.model.folderItems.count >= 4 && self.player.isLoaded && self.player.size != nil }, line: line)
    }

    private func until(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out at \(player.position), \(String(describing: player.size)), \(player.isLoaded)", line: line)
    }

    private func key(_ key: NSEvent.SpecialKey) { type(String(key.unicodeScalar)) }

    /// A key with ⌘, as the menu bar takes it.
    private func command(_ text: String, code: UInt16 = 0) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: text,
                                     charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        // The actions of the menu bar reach the delegate through the application.
        NSApp.delegate = delegate
        return NSApp.mainMenu!.performKeyEquivalent(with: event)
    }

    private func type(_ text: String, code: UInt16 = 0) {
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: text,
                                         charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
    }

    private func click(_ x: CGFloat, _ y: CGFloat, count: Int = 1) {
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { mouse(kind, x, y, count: count) }
    }

    private func mouse(_ kind: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, count: Int = 1) {
        window.sendEvent(NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: y), modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 1, clickCount: count, pressure: 1)!)
    }

    /// From the screen, as the video is drawn by the graphics card.
    private func snapshot(_ name: String) async throws {
        guard let target = ProcessInfo.processInfo.environment["ALPLAY_SNAPSHOTS"] else { return }
        window.orderFrontRegardless()
        for style in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: style)
            try await Task.sleep(for: .milliseconds(700))
            let file = URL(fileURLWithPath: target).appending(path: "\(name)\(style == .aqua ? "" : "-dark").png")
            let tool = try Process.run(URL(fileURLWithPath: "/usr/sbin/screencapture"),
                                       arguments: ["-x", "-o", "-l", "\(window.windowNumber)", file.path])
            while tool.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        }
    }
}
