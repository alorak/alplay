import CoreGraphics
import Foundation
import Mpv

/// A picture of a video, or how loud a song is over time, for the lists.
final class Poster: Sendable {
    let image: CGImage?
    let levels: [Float]
    let duration: Double

    init(image: CGImage? = nil, levels: [Float] = [], duration: Double) {
        self.image = image
        self.levels = levels
        self.duration = duration
    }
}

/// What a file says about its video.
struct VideoFacts: Sendable {
    var duration = 0.0
    /// As shown: turned as the file says, with square pixels. Zero without a picture.
    var size = CGSize.zero
    var framesPerSecond: Double?
    var videoCodec: String?
    /// "pq" or "hlg" for HDR.
    var gamma: String?
    var tracks: [Track] = []
    var metadata: [String: String] = [:]

    /// A text of the file, such as "artist". Each format writes the names in its own way.
    func text(_ name: String) -> String? {
        let value = metadata.first { $0.key.lowercased() == name }?.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
}

/// Reads videos without showing them: a picture for the lists, and the details.
enum VideoReader {
    // NSCache may be used from any thread.
    nonisolated(unsafe) private static let posters = {
        let cache = NSCache<NSString, Poster>()
        cache.totalCostLimit = 200 << 20
        return cache
    }()
    private static let queue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static func poster(_ path: String, maxPixel: Int, turns: Int = 0) async -> Poster? {
        let key = key(path, maxPixel, turns)
        if let hit = posters.object(forKey: key) { return hit }
        var poster: Poster?
        if !VideoFiles.isSound(path) {
            poster = await run {
                guard let (facts, frame) = open(path, maxPixel: maxPixel), let image = frame.flatMap({ turn($0, turns) }) else { return nil }
                return Poster(image: image, duration: facts.duration)
            }
        }
        if poster == nil, !Task.isCancelled, let facts = await run({ openSound(path) }) {
            var last: [Float] = []
            for await levels in SoundReader.levels(path, duration: facts.duration) { last = levels }
            guard !Task.isCancelled else { return nil }
            poster = Poster(levels: last, duration: facts.duration)
        }
        if let poster { posters.setObject(poster, forKey: key, cost: poster.image.map { $0.bytesPerRow * $0.height } ?? 5000) }
        return poster
    }

    /// Runs on a few threads of our own, and not at all if nobody waits for it any more.
    static func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value?) async -> Value? {
        let cancelled = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                queue.addOperation { done.resume(returning: cancelled.isSet ? nil : work()) }
            }
        } onCancel: {
            cancelled.set()
        }
    }

    static func facts(_ path: String) -> VideoFacts? {
        (VideoFiles.isSound(path) ? nil : open(path, maxPixel: nil)?.facts) ?? openSound(path)
    }

    /// How long the videos are. Files that cannot be read are left out.
    static func durations(of paths: [String]) -> [(String, Double)] {
        let found = Found()
        DispatchQueue.concurrentPerform(iterations: paths.count) { index in
            if let facts = facts(paths[index]) { found.add(paths[index], facts.duration) }
        }
        return found.all
    }

    /// Opens a video a little after its start, where it is rarely still black, and takes one frame.
    private static func open(_ path: String, maxPixel: Int?) -> (facts: VideoFacts, frame: CGImage?)? {
        guard let mpv = MpvCore(options: [
            ("pause", "yes"), ("start", "10%"), ("hr-seek", "no"), ("keep-open", "yes"), ("aid", "no"), ("sid", "no"),
            ("ao", "null"), ("sub-auto", "no"), ("audio-file-auto", "no"), ("hwdec", "no"), ("cache", "no"),
            ("sws-fast", "yes"), ("vd-lavc-threads", "2"),
            // mpv would hold the first frame back for 200 ms.
            ("video-latency-hacks", "yes"),
            // The software renderer of mpv cannot turn a video and stops alplay if it has to. We turn the frame.
            ("video-rotate", "no"),
        ]) else { return nil }
        defer { mpv.destroy() }
        let software = "sw"
        var render: OpaquePointer?
        let status = software.withCString { api in
            var parameters = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: api)),
                mpv_render_param(),
            ]
            return mpv_render_context_create(&render, mpv.handle, &parameters)
        }
        guard status >= 0, let render else { return nil }
        defer { mpv_render_context_free(render) }

        let news = DispatchSemaphore(value: 0)
        let pointer = Unmanaged.passUnretained(news).toOpaque()
        let wake: @convention(c) (UnsafeMutableRawPointer?) -> Void = {
            Unmanaged<DispatchSemaphore>.fromOpaque($0!).takeUnretainedValue().signal()
        }
        mpv_set_wakeup_callback(mpv.handle, wake, pointer)
        mpv_render_context_set_update_callback(render, wake, pointer)
        defer {
            mpv_set_wakeup_callback(mpv.handle, nil, nil)
            mpv_render_context_set_update_callback(render, nil, nil)
        }

        var deadline = DispatchTime.now() + 12
        var isSecondTry = false
        mpv.send(["loadfile", path])
        while news.wait(timeout: deadline) == .success {
            if mpv_render_context_update(render) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 {
                if let width = mpv.int("video-params/dw"), let height = mpv.int("video-params/dh"), width > 0, height > 0 {
                    let facts = facts(of: mpv, size: CGSize(width: width, height: height))
                    let degrees = facts.tracks.first { $0.kind == .video && $0.isSelected }?.degrees ?? 0
                    let frame = maxPixel.flatMap { draw(render, width, height, maxPixel: $0) }.flatMap { turn($0, degrees / 90) }
                    return (facts, frame)
                }
                skip(render)
            }
            while let event = mpv_wait_event(mpv.handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
                if event.event_id == MPV_EVENT_END_FILE, let data = event.data {
                    let reason = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee.reason
                    if reason == MPV_END_FILE_REASON_ERROR || reason == MPV_END_FILE_REASON_EOF { return nil }
                }
                // Short clips may have nothing to show from there on: take their first frame.
                if event.event_id == MPV_EVENT_PLAYBACK_RESTART, !isSecondTry, mpv.flag("eof-reached") {
                    isSecondTry = true
                    deadline = .now() + 12
                    mpv.set("start", "none")
                    mpv.send(["loadfile", path])
                }
            }
        }
        return nil
    }

    /// Opens a file for its sound alone.
    private static func openSound(_ path: String) -> VideoFacts? {
        guard let mpv = MpvCore(options: [
            ("pause", "yes"), ("vid", "no"), ("sid", "no"), ("ao", "null"), ("sub-auto", "no"), ("audio-file-auto", "no"), ("cache", "no"),
        ]) else { return nil }
        defer { mpv.destroy() }
        mpv.send(["loadfile", path])
        while let event = mpv_wait_event(mpv.handle, 12)?.pointee, event.event_id != MPV_EVENT_NONE, event.event_id != MPV_EVENT_END_FILE {
            if event.event_id == MPV_EVENT_FILE_LOADED { return facts(of: mpv, size: .zero) }
        }
        return nil
    }

    private static func facts(of mpv: MpvCore, size: CGSize) -> VideoFacts {
        var facts = VideoFacts()
        facts.duration = mpv.double("duration") ?? 0
        facts.tracks = Track.list(mpv.node("track-list"))
        let degrees = facts.tracks.first { $0.kind == .video && $0.isSelected }?.degrees ?? 0
        facts.size = (degrees / 90).isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
        facts.framesPerSecond = mpv.double("container-fps")
        facts.videoCodec = facts.tracks.first { $0.kind == .video && $0.isSelected }?.codec
        facts.gamma = mpv.string("video-params/gamma")
        facts.metadata = (mpv.node("metadata") as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        return facts
    }

    private static func skip(_ render: OpaquePointer) {
        var yes: CInt = 1
        withUnsafeMutablePointer(to: &yes) { yes in
            var parameters = [mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: yes), mpv_render_param()]
            _ = mpv_render_context_render(render, &parameters)
        }
    }

    /// The frame, reduced so that neither side is longer than `maxPixel`.
    private static func draw(_ render: OpaquePointer, _ width: Int, _ height: Int, maxPixel: Int) -> CGImage? {
        let scale = min(1, Double(maxPixel) / Double(max(width, height)))
        let columns = max(2, Int(Double(width) * scale)), rows = max(2, Int(Double(height) * scale))
        // mpv is fastest with rows that start at multiples of 64 bytes.
        guard let context = CGContext(
            data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: (columns * 4 + 63) / 64 * 64,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let pixels = context.data else { return nil }
        var size: [CInt] = [CInt(columns), CInt(rows)], rowBytes = context.bytesPerRow, wait: CInt = 0
        let status = "rgb0".withCString { format in
            size.withUnsafeMutableBufferPointer { size in
                withUnsafeMutablePointer(to: &rowBytes) { rowBytes in
                    withUnsafeMutablePointer(to: &wait) { wait in
                        var parameters = [
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: size.baseAddress),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(mutating: format)),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: rowBytes),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: pixels),
                            mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: wait),
                            mpv_render_param(),
                        ]
                        return mpv_render_context_render(render, &parameters)
                    }
                }
            }
        }
        return status >= 0 ? context.makeImage() : nil
    }

    /// Turned clockwise by quarter turns.
    static func turn(_ image: CGImage, _ turns: Int) -> CGImage? {
        let turns = QuarterTurns.normal(turns)
        guard turns != 0 else { return image }
        let width = turns.isMultiple(of: 2) ? image.width : image.height
        let height = turns.isMultiple(of: 2) ? image.height : image.width
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .none
        // The y axis points up, so a negative angle turns clockwise.
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.rotate(by: -CGFloat(turns) * .pi / 2)
        context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return context.makeImage()
    }

    /// Contains the date of the file, so that an edited video is read again.
    private static func key(_ path: String, _ maxPixel: Int, _ turns: Int) -> NSString {
        "\(maxPixel)|\(QuarterTurns.normal(turns))|\(stamp(path))|\(path)" as NSString
    }

    static func stamp(_ path: String) -> Double {
        let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        return date?.timeIntervalSince1970 ?? 0
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(String, Double)] = []
        var all: [(String, Double)] { lock.withLock { list } }
        func add(_ path: String, _ duration: Double) { lock.withLock { list.append((path, duration)) } }
    }
}
