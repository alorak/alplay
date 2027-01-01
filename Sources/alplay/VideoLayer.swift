import AppKit
import Mpv
import OpenGL.GL3

/// Where mpv draws the video. The frames come and are drawn on a thread of their own, so a
/// busy window does not hold the video up.
final class VideoLayer: CAOpenGLLayer, @unchecked Sendable {
    private let core: MpvCore
    private let pixelFormat: CGLPixelFormatObj
    private let context: CGLContextObj
    private let queue = DispatchQueue(label: "com.alorak.alplay.video", qos: .userInteractive)
    /// One drawing at a time, from our thread or from macOS.
    private let drawing = NSRecursiveLock()
    private let state = NSLock()
    private var render: OpaquePointer?
    /// mpv has a new frame that was not drawn yet.
    private var hasFrame = false
    /// The same frame is needed again, in another size.
    private var isStale = false
    private var drawn = 0

    init(core: MpvCore) {
        self.core = core
        pixelFormat = Self.makePixelFormat()
        var context: CGLContextObj?
        CGLCreateContext(pixelFormat, nil, &context)
        guard let context else { fatalError("OpenGL is not available") }
        self.context = context
        // Waiting for the screen here would hold up mpv, which keeps the time itself.
        var interval: GLint = 1
        CGLSetParameter(context, kCGLCPSwapInterval, &interval)
        super.init()
        isOpaque = true
        backgroundColor = .black
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        autoresizingMask = []
        connect()
    }

    /// For the copies that macOS animates.
    override init(layer: Any) {
        let other = layer as! VideoLayer
        core = other.core
        pixelFormat = other.pixelFormat
        context = other.context
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func makePixelFormat() -> CGLPixelFormatObj {
        let core = [kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(UInt32(kCGLOGLPVersion_3_2_Core.rawValue))]
        let fast = [kCGLPFAAccelerated, kCGLPFADoubleBuffer, kCGLPFAAllowOfflineRenderers, kCGLPFASupportsAutomaticGraphicsSwitching]
        // Without a graphics card, as in a virtual machine, macOS draws by itself.
        for attributes in [core + fast, core + [kCGLPFADoubleBuffer], core] {
            var format: CGLPixelFormatObj?, count: GLint = 0
            CGLChoosePixelFormat(attributes + [CGLPixelFormatAttribute(0)], &format, &count)
            if let format { return format }
        }
        fatalError("OpenGL is not available")
    }

    private func connect() {
        CGLLockContext(context)
        defer { CGLUnlockContext(context) }
        CGLSetCurrentContext(context)
        var functions = mpv_opengl_init_params(get_proc_address: { _, name in
            guard let name, let openGL = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString),
                  let symbol = CFStringCreateWithCString(nil, name, CFStringBuiltInEncodings.ASCII.rawValue) else { return nil }
            return CFBundleGetFunctionPointerForName(openGL, symbol)
        }, get_proc_address_ctx: nil)
        let status = "opengl".withCString { api in
            withUnsafeMutablePointer(to: &functions) { functions in
                var parameters = [
                    mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: api)),
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: functions),
                    mpv_render_param(),
                ]
                return mpv_render_context_create(&render, core.handle, &parameters)
            }
        }
        guard status >= 0, let render else {
            return NSLog("alplay: mpv cannot draw: \(String(cString: mpv_error_string(status)))")
        }
        mpv_render_context_set_update_callback(render, {
            Unmanaged<VideoLayer>.fromOpaque($0!).takeUnretainedValue().frameArrived()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Lets go of mpv, before mpv itself stops.
    func disconnect() {
        drawing.withLock {
            guard let render else { return }
            mpv_render_context_set_update_callback(render, nil, nil)
            CGLLockContext(context)
            CGLSetCurrentContext(context)
            mpv_render_context_free(render)
            CGLUnlockContext(context)
            self.render = nil
        }
    }

    // MARK: Drawing

    /// How often a picture was drawn so far.
    var drawings: Int { state.withLock { drawn } }

    private func frameArrived() {
        queue.async { [weak self] in
            guard let self else { return }
            self.drawing.withLock {
                guard let render = self.render,
                      mpv_render_context_update(render) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else { return }
                self.state.withLock { self.hasFrame = true }
                self.display()
                // macOS draws nothing that is not in view. mpv must not wait for it.
                if self.state.withLock({ defer { self.hasFrame = false }; return self.hasFrame }) { self.skip(render) }
            }
        }
    }

    /// Draws the frame again, after the layer changed its size.
    func redraw() {
        state.withLock { isStale = true }
        queue.async { [weak self] in self?.display() }
    }

    override func display() {
        drawing.withLock {
            super.display()
            // Away from the main thread nobody else hands the picture to the screen.
            if !Thread.isMainThread { CATransaction.flush() }
        }
    }

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj { CGLRetainPixelFormat(pixelFormat) }

    override func copyCGLContext(forPixelFormat format: CGLPixelFormatObj) -> CGLContextObj { CGLRetainContext(context) }

    override func canDraw(inCGLContext context: CGLContextObj, pixelFormat: CGLPixelFormatObj,
                          forLayerTime time: CFTimeInterval, displayTime: UnsafePointer<CVTimeStamp>?) -> Bool {
        state.withLock { hasFrame || isStale }
    }

    override func draw(inCGLContext context: CGLContextObj, pixelFormat: CGLPixelFormatObj,
                       forLayerTime time: CFTimeInterval, displayTime: UnsafePointer<CVTimeStamp>?) {
        state.withLock { hasFrame = false; isStale = false; drawn += 1 }
        glClearColor(0, 0, 0, 1)
        glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
        if let render {
            var buffer: GLint = 0, view: [GLint] = [0, 0, 0, 0]
            glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &buffer)
            glGetIntegerv(GLenum(GL_VIEWPORT), &view)
            var target = mpv_opengl_fbo(fbo: buffer, w: view[2], h: view[3], internal_format: 0)
            var flip: CInt = 1, wait: CInt = 0
            withUnsafeMutablePointer(to: &target) { target in
                withUnsafeMutablePointer(to: &flip) { flip in
                    withUnsafeMutablePointer(to: &wait) { wait in
                        var parameters = [
                            mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: target),
                            mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flip),
                            mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: wait),
                            mpv_render_param(),
                        ]
                        _ = mpv_render_context_render(render, &parameters)
                    }
                }
            }
        }
        glFlush()
    }

    private func skip(_ render: OpaquePointer) {
        CGLLockContext(context)
        defer { CGLUnlockContext(context) }
        CGLSetCurrentContext(context)
        var yes: CInt = 1
        withUnsafeMutablePointer(to: &yes) { yes in
            var parameters = [mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: yes), mpv_render_param()]
            _ = mpv_render_context_render(render, &parameters)
        }
    }
}
