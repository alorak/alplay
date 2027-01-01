import Foundation
import Mpv

/// Reads how loud a song is from its start to its end, for the bars that stand for it.
enum SoundReader {
    private static let rate = 8000
    // NSCache may be used from any thread.
    nonisolated(unsafe) private static let known = NSCache<NSString, Levels>()

    private final class Levels: Sendable {
        let values: [Float]
        init(_ values: [Float]) { self.values = values }
    }

    /// From 0 to 1, in equal steps of time. The list comes again with each part that was read.
    static func levels(_ path: String, duration: Double) -> AsyncStream<[Float]> {
        AsyncStream { news in
            let work = Task.detached(priority: .userInitiated) {
                defer { news.finish() }
                let key = "\(VideoReader.stamp(path))|\(path)" as NSString
                if let levels = known.object(forKey: key) {
                    news.yield(levels.values)
                    return
                }
                guard duration > 0 else { return }
                // A part is a minute. Of sounds longer than an hour, each part is the first minute of a longer stretch.
                let parts = min(60, max(1, Int((duration / 60).rounded(.up)))), stretch = duration / Double(parts)
                let steps = max(20, 1200 / parts)
                var loudness = [Float](repeating: 0, count: parts * steps)
                await withTaskGroup(of: (Int, [Float]).self) { group in
                    for part in 0..<parts {
                        group.addTask {
                            (part, await VideoReader.run { read(path, from: stretch * Double(part), seconds: min(stretch, 60), steps: steps) } ?? [])
                        }
                    }
                    for await (part, found) in group where !Task.isCancelled && found.count == steps {
                        loudness.replaceSubrange(part * steps..<(part + 1) * steps, with: found)
                        news.yield(scaled(loudness))
                    }
                }
                if !Task.isCancelled { known.setObject(Levels(scaled(loudness)), forKey: key) }
            }
            news.onTermination = { _ in work.cancel() }
        }
    }

    /// The loudest place reaches the top, also in a quiet recording.
    private static func scaled(_ loudness: [Float]) -> [Float] {
        let top = max(loudness.max() ?? 0, 0.002)
        return loudness.map { pow($0 / top, 0.8) }
    }

    /// As many values as the window has place for.
    static func bars(_ count: Int, of levels: [Float]) -> [Float] {
        guard count > 0, !levels.isEmpty else { return [Float](repeating: 0, count: max(0, count)) }
        return (0..<count).map { index in
            let from = index * levels.count / count, to = max(from + 1, (index + 1) * levels.count / count)
            return levels[from..<min(to, levels.count)].max() ?? 0
        }
    }

    /// Lets mpv write the samples into a file instead of playing them, which it does as fast as it can.
    private static func read(_ path: String, from start: Double, seconds: Double, steps: Int) -> [Float]? {
        let file = FileManager.default.temporaryDirectory.appending(path: "alplay-\(UUID().uuidString).raw")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let mpv = MpvCore(options: [
            ("vid", "no"), ("sid", "no"), ("ao", "pcm"), ("ao-pcm-file", file.path), ("ao-pcm-waveheader", "no"),
            ("audio-format", "s16"), ("audio-samplerate", "\(rate)"), ("audio-channels", "mono"), ("gapless-audio", "no"),
            ("start", "\(start)"), ("length", "\(seconds)"), ("hr-seek", "yes"), ("audio-file-auto", "no"), ("sub-auto", "no"),
        ]) else { return nil }
        mpv.send(["loadfile", path])
        while let event = mpv_wait_event(mpv.handle, 20)?.pointee, event.event_id != MPV_EVENT_NONE, event.event_id != MPV_EVENT_END_FILE {}
        // mpv closes the file now.
        mpv.destroy()
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count > 1 else { return nil }
        let expected = Int(seconds * Double(rate))
        return data.withUnsafeBytes { bytes in
            let samples = bytes.bindMemory(to: Int16.self)
            return (0..<steps).map { step in
                let from = step * expected / steps, to = min(samples.count, (step + 1) * expected / steps)
                guard from < to else { return 0 }
                var sum = 0.0
                for index in from..<to { sum += Double(samples[index]) * Double(samples[index]) }
                return Float((sum / Double(to - from)).squareRoot() / 32768)
            }
        }
    }
}
