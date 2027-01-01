import AppKit

/// Shows one video, as large as the window allows. A double-click fills the screen with it.
final class CanvasView: NSView {
    let player: Player
    var onStep: (Int) -> Void = { _ in }
    var onClick: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    var onPointer: () -> Void = {}
    /// Without the space around the video, for full screen.
    var isBare = false {
        didSet {
            // In the window the layer has the shape of the video, up to a part of a pixel.
            player.keepsShape = isBare
            needsLayout = true
            needsDisplay = true
        }
    }

    private let sheet = CALayer()
    let video: VideoLayer
    private(set) var path: String?
    private var click: DispatchWorkItem?
    private var travelled = CGSize.zero
    private var hasStepped = false

    override init(frame: NSRect) {
        let player = Player()
        self.player = player
        video = VideoLayer(core: player.core)
        super.init(frame: frame)
        wantsLayer = true
        // Without this macOS lets a view draw beyond its own place, here over the top bar and the sidebar.
        clipsToBounds = true
        sheet.backgroundColor = .black
        sheet.shadowColor = NSColor(hex: 0x1a2942).cgColor
        sheet.shadowRadius = 7
        sheet.shadowOffset = CGSize(width: 0, height: -4)
        for part in [sheet, video] {
            part.isHidden = true
            layer?.addSublayer(part)
        }
        player.onSize = { [weak self] in self?.placeVideo() }
        player.onSoundOnly = { [weak self] in self?.hideVideo() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Stops mpv, before alplay quits.
    func shutDown() {
        video.disconnect()
        player.shutDown()
    }

    // MARK: Showing

    /// Plays a video from `start`, turned clockwise by quarter turns. The open one just goes on.
    func show(_ path: String?, turns: Int = 0, from start: Double? = nil) {
        if let path, path == self.path, player.isLoaded { return player.play() }
        self.path = path
        guard let path else {
            player.unload()
            return hideVideo()
        }
        if VideoFiles.isSound(path) { hideVideo() }
        player.load(path, at: start, turns: turns)
    }

    /// Takes the last video away, for a file that cannot be shown.
    func hideVideo() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheet.isHidden = true
        video.isHidden = true
        CATransaction.commit()
    }

    /// The file has a new name, and plays on.
    func renamed(to path: String) { self.path = path }

    /// The place of the video: in the middle, as large as possible.
    private var videoFrame: CGRect {
        guard let size = player.size else { return .zero }
        // In full screen, subtitles may use the black bars as well.
        if isBare { return bounds }
        let width = max(40, bounds.width - 48), height = max(40, bounds.height - 48)
        let scale = min(width / size.width, height / size.height)
        let shown = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        return CGRect(x: ((bounds.width - shown.width) / 2).rounded(), y: ((bounds.height - shown.height) / 2).rounded(),
                      width: shown.width, height: shown.height)
    }

    private func placeVideo() {
        let frame = videoFrame, isHidden = player.size == nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.isHidden = isHidden
        sheet.isHidden = isHidden || isBare
        if !isHidden {
            let scale = window?.backingScaleFactor ?? 2
            if video.frame != frame || video.contentsScale != scale {
                video.contentsScale = scale
                video.frame = frame
                sheet.frame = frame
                sheet.shadowPath = CGPath(rect: sheet.bounds.insetBy(dx: 1, dy: 1), transform: nil)
                video.setNeedsDisplay()
            }
            sheet.shadowOpacity = effectiveAppearance.isDark ? 0.8 : 0.22
            video.redraw()
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        if player.size != nil { placeVideo() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    // MARK: Focus

    /// The video has the keyboard focus, or macOS would frame the first button.
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.initialFirstResponder = self
        window?.makeFirstResponder(self)
    }

    // MARK: Mouse

    /// A click plays or pauses, a double-click changes to full screen and back. The first waits
    /// until it is clear that no second one follows.
    override func mouseUp(with event: NSEvent) {
        click?.cancel()
        click = nil
        if event.clickCount == 2 { return onDoubleClick() }
        guard event.clickCount == 1 else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.onClick() } }
        click = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    override func mouseMoved(with event: NSEvent) { onPointer() }

    /// A sideways swipe opens the next video, and up or down changes the volume.
    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began { travelled = .zero; hasStepped = false }
        guard event.momentumPhase.isEmpty, path != nil else { return }
        let isUpright = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        travelled.width += event.scrollingDeltaX
        travelled.height += event.scrollingDeltaY
        if isUpright, !hasStepped {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 4 : event.scrollingDeltaY * 2
            // With natural scrolling, fingers that move up give a negative number.
            player.setVolume(player.volume + (event.isDirectionInvertedFromDevice ? -delta : delta))
            onPointer()
        } else if event.hasPreciseScrollingDeltas, !hasStepped, abs(travelled.width) > 45,
                  abs(travelled.width) > abs(travelled.height) * 1.5 {
            hasStepped = true
            onStep(travelled.width < 0 ? 1 : -1)
        }
    }

    // MARK: Drawing

    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true
        needsLayout = true
    }

    /// The background with its dots.
    override func draw(_ dirtyRect: NSRect) {
        if isBare {
            NSColor.black.setFill()
            dirtyRect.fill()
            return
        }
        Theme.canvas.setFill()
        dirtyRect.fill()
        NSGraphicsContext.saveGraphicsState()
        // The dots start at the top left corner, whatever the height.
        NSGraphicsContext.current?.patternPhase = NSPoint(x: 0, y: bounds.height)
        Self.dots(dark: effectiveAppearance.isDark).setFill()
        dirtyRect.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static var dotPatterns: [Bool: NSColor] = [:]

    /// One dot every 19 points, as a pattern that fills the background in one go.
    private static func dots(dark: Bool) -> NSColor {
        if let pattern = dotPatterns[dark] { return pattern }
        let color = Theme.canvasDot.usingColorSpace(.sRGB) ?? .gray
        let image = NSImage(size: NSSize(width: 19, height: 19), flipped: true) { _ in
            color.setFill()
            NSBezierPath(ovalIn: CGRect(x: 9.5 - 0.8, y: 9.5 - 0.8, width: 1.6, height: 1.6)).fill()
            return true
        }
        let pattern = NSColor(patternImage: image)
        dotPatterns[dark] = pattern
        return pattern
    }
}
