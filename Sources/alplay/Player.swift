import AppKit
import Mpv
import Observation

/// Plays one video at a time. The window reads what it shows from here.
@MainActor @Observable
final class Player {
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var isEnded = false
    /// The user wants it to play. It still waits while the list covers it.
    private(set) var isPlaying = false
    private(set) var isLoaded = false
    private(set) var tracks: [Track] = []
    /// As shown, turned. Nil until the first frame, and for files with sound alone.
    private(set) var size: CGSize?
    private(set) var speed = 1.0
    private(set) var volume = Player.storedVolume
    private(set) var isMuted = false
    /// Where the scrubber is held.
    private(set) var scrubbed: Double?

    static let speeds = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3]

    @ObservationIgnored let core: MpvCore
    /// Called when a video is ready (true) or cannot be read (false).
    @ObservationIgnored var onLoad: (Bool) -> Void = { _ in }
    @ObservationIgnored var onSize: () -> Void = {}
    @ObservationIgnored var onSoundOnly: () -> Void = {}
    @ObservationIgnored var onEnd: () -> Void = {}
    /// Black bars where the place has another shape than the video. Otherwise the video fills it.
    @ObservationIgnored var keepsShape = false { didSet { core.set("keepaspect", keepsShape ? "yes" : "no") } }
    /// The list lies over the video.
    @ObservationIgnored private var isCovered = false
    @ObservationIgnored private var generation: UInt64 = 0
    /// mpv numbers the files it opens; this is the one we wait for.
    @ObservationIgnored private var entry: Int?
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var shape = (width: 0, height: 0, degrees: 0)
    @ObservationIgnored private var awake: (activity: NSObjectProtocol, isForSound: Bool)?
    /// The last time that mpv told, and when.
    @ObservationIgnored private var tick = (time: 0.0, at: 0.0)
    @ObservationIgnored private var isShutDown = false
    @ObservationIgnored private let bell = Bell()

    private enum Property: UInt64, CaseIterable {
        case position = 1, duration, isEnded, width, height, degrees, tracks

        var name: String {
            switch self {
            case .position: "time-pos"
            case .duration: "duration"
            case .isEnded: "eof-reached"
            case .width: "video-params/dw"
            case .height: "video-params/dh"
            case .degrees: "video-params/rotate"
            case .tracks: "track-list"
            }
        }

        var format: mpv_format {
            switch self {
            case .position, .duration: MPV_FORMAT_DOUBLE
            case .isEnded: MPV_FORMAT_FLAG
            case .width, .height, .degrees: MPV_FORMAT_INT64
            case .tracks: MPV_FORMAT_NODE
            }
        }
    }

    /// Tells the main thread that mpv has news, once until it has looked.
    private final class Bell: @unchecked Sendable {
        private let lock = NSLock()
        private var hasRung = false
        weak var player: Player?

        /// mpv calls it from threads of its own.
        static let wake: @convention(c) (UnsafeMutableRawPointer?) -> Void = {
            Unmanaged<Bell>.fromOpaque($0!).takeUnretainedValue().ring()
        }

        func ring() {
            guard lock.withLock({ defer { hasRung = true }; return !hasRung }) else { return }
            DispatchQueue.main.async {
                self.lock.withLock { self.hasRung = false }
                MainActor.assumeIsolated { self.player?.readEvents() }
            }
        }
    }

    init() {
        // The languages of the user, both as "tr" and as "tur".
        let languages = Locale.preferredLanguages.prefix(3).compactMap { Locale.Language(identifier: $0).languageCode }
            .flatMap { [$0.identifier(.alpha2), $0.identifier(.alpha3)] }.compactMap { $0 }.joined(separator: ",")
        guard let core = MpvCore(options: [
            // Stays on the last frame at the end, ready to go back.
            ("keep-open", "yes"), ("keep-open-pause", "no"),
            ("hwdec", "auto-safe"), ("sub-auto", "fuzzy"), ("audio-file-auto", "no"), ("slang", languages),
            ("volume", "\(Player.storedVolume)"), ("audio-client-name", "alplay"),
            // Frames are shown as soon as they are drawn, so they come when they are due and not earlier.
            ("video-timing-offset", "0"),
            ("keepaspect", "no"),
            // The layer that mpv draws into has the colours of sRGB.
            ("target-prim", "bt.709"),
        ]) else { fatalError("mpv could not be started") }
        self.core = core
        bell.player = self
        mpv_set_wakeup_callback(core.handle, Bell.wake, Unmanaged.passUnretained(bell).toOpaque())
    }

    /// The layer must have let go of mpv before.
    func shutDown() {
        guard !isShutDown else { return }
        isShutDown = true
        stayAwake(false)
        mpv_set_wakeup_callback(core.handle, nil, nil)
        core.destroy()
    }

    /// The file has sound but no picture, such as a song.
    var isSoundOnly: Bool { isLoaded && !tracks.isEmpty && tracks(.video).isEmpty }

    /// The position between two messages of mpv, for what moves smoothly.
    var now: Double {
        guard isPlaying, !isCovered, !isEnded else { return position }
        let time = tick.time + min(0.5, CACurrentMediaTime() - tick.at) * speed
        return duration > 0 ? min(duration, time) : time
    }

    // MARK: Opening

    func load(_ path: String, at start: Double?, turns: Int) {
        reset()
        generation += 1
        var options = "video-rotate=\(QuarterTurns.normal(turns) * 90)"
        if let start { options += ",start=\(start)" }
        isPlaying = true
        core.send(["loadfile", path, "replace", options], reply: generation)
        applyPause()
    }

    func unload() {
        reset()
        generation += 1
        isPlaying = false
        core.send(["stop"])
        applyPause()
    }

    private func reset() {
        entry = nil
        hasStarted = false
        isLoaded = false
        isEnded = false
        position = 0
        duration = 0
        tick = (0, CACurrentMediaTime())
        scrubbed = nil
        tracks = []
        shape = (0, 0, 0)
        size = nil
    }

    // MARK: Playing

    func play() {
        if isEnded { seek(to: 0) }
        isPlaying = true
        applyPause()
    }

    func pause() {
        isPlaying = false
        applyPause()
    }

    func togglePlaying() { if isPlaying && !isEnded { pause() } else { play() } }

    /// While the list covers the video it waits, and goes on afterwards.
    func cover(_ isCovered: Bool) {
        guard isCovered != self.isCovered else { return }
        self.isCovered = isCovered
        applyPause()
    }

    private func applyPause() {
        let isRunning = isPlaying && !isCovered
        core.set("pause", isRunning ? "no" : "yes")
        stayAwake(isRunning && !isEnded)
    }

    /// The screen does not go dark during a video. For a song only the computer stays awake.
    private func stayAwake(_ isOn: Bool) {
        let isForSound = isSoundOnly
        if let awake, !isOn || awake.isForSound != isForSound {
            ProcessInfo.processInfo.endActivity(awake.activity)
            self.awake = nil
        }
        if isOn, awake == nil {
            let options: ProcessInfo.ActivityOptions = isForSound ? .userInitiated : [.userInitiated, .idleDisplaySleepDisabled]
            awake = (ProcessInfo.processInfo.beginActivity(options: options, reason: "Playing"), isForSound)
        }
    }

    // MARK: Moving

    func seek(to time: Double, isExact: Bool = true) {
        guard isLoaded else { return }
        let time = max(0, duration > 0 ? min(time, duration) : time)
        position = time
        tick = (time, CACurrentMediaTime())
        core.send(["seek", "\(time)", "absolute\(isExact ? "+exact" : "+keyframes")"])
    }

    func seek(by seconds: Double) { seek(to: position + seconds) }

    /// While the knob is held, the nearest key frames are shown: they are fast. The exact place follows.
    func scrub(to time: Double) {
        guard isLoaded, scrubbed != time else { return }
        scrubbed = time
        core.send(["seek", "\(time)", "absolute+keyframes"])
    }

    func endScrubbing() {
        guard let time = scrubbed else { return }
        scrubbed = nil
        seek(to: time)
    }

    /// One frame on (1) or back (-1), and stops there.
    func stepFrame(_ step: Int) {
        guard isLoaded else { return }
        isPlaying = false
        stayAwake(false)
        core.send([step > 0 ? "frame-step" : "frame-back-step"])
    }

    // MARK: Sound, speed and tracks

    private static var storedVolume: Double { UserDefaults.standard.object(forKey: "volume") as? Double ?? 100 }

    func setVolume(_ volume: Double) {
        self.volume = min(100, max(0, volume.rounded()))
        UserDefaults.standard.set(self.volume, forKey: "volume")
        core.set("volume", "\(self.volume)")
        if isMuted, self.volume > 0 { toggleMute() }
    }

    func toggleMute() {
        isMuted.toggle()
        core.set("mute", isMuted ? "yes" : "no")
    }

    func setSpeed(_ speed: Double) {
        self.speed = speed
        core.set("speed", "\(speed)")
    }

    /// To the next faster (1) or slower (-1) speed.
    func changeSpeed(by step: Int) {
        let index = Self.speeds.firstIndex(of: speed) ?? 3
        setSpeed(Self.speeds[min(Self.speeds.count - 1, max(0, index + step))])
    }

    func tracks(_ kind: Track.Kind) -> [Track] { tracks.filter { $0.kind == kind } }

    /// Nil turns subtitles off.
    func choose(_ kind: Track.Kind, _ id: Int?) {
        core.set(kind == .audio ? "aid" : "sid", id.map { "\($0)" } ?? "no")
    }

    /// The next subtitles, and after the last ones none. Returns what is on then.
    func nextSubtitles() -> Track? {
        let all = tracks(.sub), index = all.firstIndex(where: \.isSelected).map { $0 + 1 } ?? 0
        let next = all.indices.contains(index) ? all[index] : nil
        choose(.sub, next?.id)
        return next
    }

    func addSubtitles(_ path: String) { core.send(["sub-add", path, "select"]) }

    func setTurns(_ turns: Int) { core.set("video-rotate", "\(QuarterTurns.normal(turns) * 90)") }

    // MARK: News from mpv

    private func readEvents() {
        while !isShutDown, let event = mpv_wait_event(core.handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            switch event.event_id {
            case MPV_EVENT_COMMAND_REPLY:
                // The answer to our last "loadfile" says which number the file has.
                guard event.reply_userdata == generation, event.error >= 0, let data = event.data else { break }
                let result = data.assumingMemoryBound(to: mpv_event_command.self).pointee.result
                entry = (MpvCore.value(of: result) as? [String: Any])?["playlist_entry_id"] as? Int
            case MPV_EVENT_START_FILE:
                guard let data = event.data, let entry else { break }
                hasStarted = Int(data.assumingMemoryBound(to: mpv_event_start_file.self).pointee.playlist_entry_id) == entry
                if hasStarted { observe() }
            case MPV_EVENT_FILE_LOADED:
                guard hasStarted else { break }
                isLoaded = true
                onLoad(true)
            case MPV_EVENT_END_FILE:
                guard let data = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee,
                      let entry, Int(data.playlist_entry_id) == entry, data.reason == MPV_END_FILE_REASON_ERROR else { break }
                reset()
                isPlaying = false
                stayAwake(false)
                onLoad(false)
            case MPV_EVENT_PROPERTY_CHANGE:
                guard hasStarted, let property = Property(rawValue: event.reply_userdata), let data = event.data else { break }
                changed(property, data.assumingMemoryBound(to: mpv_event_property.self).pointee)
            default: break
            }
        }
    }

    /// Anew for each video: mpv says nothing about a value that is the same as in the last one.
    private func observe() {
        for property in Property.allCases {
            mpv_unobserve_property(core.handle, property.rawValue)
            mpv_observe_property(core.handle, property.rawValue, property.name, property.format)
        }
    }

    private func changed(_ property: Property, _ news: mpv_event_property) {
        // Without data, the video does not have it (any more).
        let data = news.format == MPV_FORMAT_NONE ? nil : news.data
        switch property {
        case .position:
            guard let time = data?.load(as: Double.self), scrubbed == nil else { return }
            tick = (max(0, time), CACurrentMediaTime())
            // The clock need not follow every frame.
            if abs(time - position) >= 0.1 || !isPlaying || isEnded { position = max(0, time) }
        case .duration: duration = data?.load(as: Double.self) ?? 0
        case .isEnded:
            let isEnded = (data?.load(as: CInt.self) ?? 0) != 0
            guard isEnded != self.isEnded else { return }
            self.isEnded = isEnded
            stayAwake(isPlaying && !isCovered && !isEnded)
            if isEnded, isPlaying, scrubbed == nil {
                position = duration
                onEnd()
            }
        case .width: shape.width = Int(data?.load(as: Int64.self) ?? 0); reshape()
        case .height: shape.height = Int(data?.load(as: Int64.self) ?? 0); reshape()
        case .degrees: shape.degrees = Int(data?.load(as: Int64.self) ?? 0); reshape()
        case .tracks:
            guard let node = data?.load(as: mpv_node.self) else { return }
            let tracks = Track.list(MpvCore.value(of: node))
            guard tracks != self.tracks else { return }
            self.tracks = tracks
            if !tracks.isEmpty, self.tracks(.video).isEmpty { onSoundOnly() }
            stayAwake(isPlaying && !isCovered && !isEnded)
        }
    }

    /// The size for the window. mpv keeps it while it opens the next file, so the last one stays meanwhile.
    private func reshape() {
        guard shape.width > 0, shape.height > 0 else { return }
        let isSideways = !(shape.degrees / 90).isMultiple(of: 2)
        let new = isSideways ? CGSize(width: shape.height, height: shape.width) : CGSize(width: shape.width, height: shape.height)
        guard new != size else { return }
        size = new
        onSize()
    }
}
