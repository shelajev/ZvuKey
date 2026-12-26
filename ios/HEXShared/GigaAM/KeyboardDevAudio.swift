import Accelerate
import AVFAudio
import Foundation

/// The keyboard writes mono 16 kHz WAV. Read one bounded window at a time
/// and seek back to the split so even long recordings use the same memory.
nonisolated enum KeyboardDevAudio {
    private static let rate = GigaAMSegments.sampleRate

    static func transcribe(
        _ url: URL, recover: Bool = CompactUltraModel.devOnly,
        windowLimit: () -> Int = { KeyboardDevBudget.window },
        report: (String) -> Void = { _ in },
        recognize: (ArraySlice<Float>) throws -> String
    ) throws -> String {
        let input = try AVAudioFile(forReading: url)
        let format = input.processingFormat
        guard format.sampleRate == Double(rate), format.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)
        else { throw GigaAMError.decode }
        let minimum = Int(EmptyCapture.minimumDuration * Double(rate))
        guard input.length >= minimum else { throw GigaAMError.noSpeech }
        var start: AVAudioFramePosition = 0
        var phrases = [String]()
        var retryEnd: AVAudioFramePosition?
        var index = 0
        var recognized = false
        var decodeFailed = false
        // Once headroom has cost a recording its long windows, it keeps the short ones.
        var cap = Int.max
        func currentCap() -> Int {
            cap = min(cap, windowLimit())
            return cap
        }
        while start < input.length {
            index += 1
            try Task.checkCancellation()
            let origin = start
            let originalRetryEnd = retryEnd
            let retrying = retryEnd != nil
            let remaining = Int((retryEnd ?? input.length) - start)
            let window = currentCap()
            let multi = recover && (start > 0 || remaining > window || retrying)
            let count = min(window, remaining)
            input.framePosition = start
            // A successful AVAudioFile read can return fewer frames than requested.
            // Keep just a small scratch buffer alongside the decoder window.
            var samples = [Float]()
            samples.reserveCapacity(count)
            while samples.count < count {
                try Task.checkCancellation()
                let requested = min(Int(buffer.frameCapacity), count - samples.count)
                try input.read(into: buffer, frameCount: AVAudioFrameCount(requested))
                let read = Int(buffer.frameLength)
                guard read > 0, read <= requested, let channel = buffer.floatChannelData?[0] else {
                    throw GigaAMError.decode
                }
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: read))
            }
            guard samples.allSatisfy(\.isFinite) else { throw GigaAMError.decode }
            // Leave enough context for the last phrase instead of a subsecond stub.
            let tail = multi ? rate : minimum
            let limit = min(window, remaining - tail)
            let end: Int
            var cut = "end"
            if retrying && remaining > window / 2 {
                // The range may have been read under a longer cap than this one.
                let most = min(remaining * 3 / 5, remaining - minimum, count)
                let split = boundary(in: samples, limit: most, lower: min(remaining * 2 / 5, most), adaptive: recover)
                end = split.end
                cut = split.paused ? "pause" : "quietest"
            } else if remaining <= window {
                end = count
            } else {
                let split = boundary(in: samples, limit: limit, lower: window / 2, adaptive: recover)
                end = split.end
                cut = split.paused ? "pause" : "quietest"
            }
            let segment = samples[..<end]
            start += AVAudioFramePosition(end)
            if start == retryEnd { retryEnd = nil }
            let label = "Dev #\(index) \(end * 1000 / rate)ms cap\(window / rate)s \(cut)"
            guard vDSP.maximumMagnitude(segment) > 0.0001 else {
                report(label + " silence")
                continue
            }
            // Headroom can fall while the audio is read. Nothing from this window
            // was recognized yet, so read the same range again in shorter pieces.
            guard end <= currentCap() else {
                start = origin
                retryEnd = originalRetryEnd
                report(label + " cap fell to \(cap / rate)s")
                continue
            }
            let long = end > KeyboardDevBudget.shortWindow
            let canRetry = multi || (recover && (long || end >= window - rate / 5))
            var phrase = ""
            var failed = false
            do {
                phrase = try recognize(segment)
            } catch GigaAMError.decode where canRetry {
                failed = true
            }
            if canRetry && phrase.isEmpty {
                // Very quiet pauses can still have a nonzero noise floor.
                if !failed && vDSP.maximumMagnitude(segment) < 0.001 {
                    report(label + " quiet")
                    continue
                }
                report(label + (failed ? " decode error" : " empty"))
                try Task.checkCancellation()
                // Give edge phonemes some silence without borrowing words from
                // adjacent windows. Never exceed the original sample budget.
                // Measured again: the failed attempt may have cost headroom.
                let pad = max(0, min(rate / 4, (currentCap() - end) / 2))
                if (long || pad < rate / 10) && !retrying {
                    // Reread only the failed range. Split it near a pause and
                    // never reinsert samples from a successful window. An 8 s
                    // failure always comes back in pieces of 5 s or less.
                    retryEnd = start
                    start = origin
                    report(label + " split retry")
                    continue
                }
                if pad > 0 {
                    var padded = [Float](repeating: 0, count: end + 2 * pad)
                    padded.replaceSubrange(pad..<(pad + end), with: segment)
                    do {
                        phrase = try recognize(padded[...])
                    } catch GigaAMError.decode {
                        failed = true
                    }
                }
                if phrase.isEmpty {
                    decodeFailed = decodeFailed || failed
                    if phrases.last != "[…]" { phrases.append("[…]") }
                    report(label + " gap")
                    continue
                }
                report(label + " recovered")
            }
            guard !phrase.isEmpty else {
                throw start == input.length && phrases.isEmpty ? GigaAMError.noSpeech : GigaAMError.decode
            }
            recognized = true
            phrases.append(phrase)
            report(label + " ok")
        }
        try Task.checkCancellation()
        guard recognized else { throw decodeFailed ? GigaAMError.decode : GigaAMError.noSpeech }
        return phrases.joined(separator: " ")
    }

    /// Prefer the middle of a pause of at least 150 ms in the second half. For
    /// continuous speech use the quietest stretch and leave a decodable final window.
    /// `adaptive` measures pauses against the room's noise and looks for a 120 ms
    /// minimum, longer than most consonant closures inside a word. Without it the
    /// cut is the released build's: a fixed threshold and a 50 ms minimum.
    private static func boundary(
        in samples: [Float], limit: Int, lower: Int, adaptive: Bool
    ) -> (end: Int, paused: Bool) {
        let step = adaptive ? rate / 100 : rate / 20
        let width = adaptive ? rate * 3 / 25 : step
        let threshold = adaptive ? pauseThreshold(samples, step: step) : 0.001
        // Ignore rounding differences between equally loud stretches.
        let margin: Float = adaptive ? 0.99 : 1
        var quietest = Float.infinity
        var split = limit
        var longest = 0
        var silence = 0
        for end in stride(from: max(lower, width), through: limit, by: step) {
            silence = vDSP.rootMeanSquare(samples[(end - step)..<end]) < threshold ? silence + step : 0
            if silence >= rate * 3 / 20, silence >= longest {
                longest = silence
                split = end - silence / 2
            } else if longest == 0 {
                let rms = vDSP.rootMeanSquare(samples[(end - width)..<end])
                guard rms < quietest * margin else { continue }
                quietest = rms
                split = end - width / 2
            }
        }
        return (split, longest > 0)
    }

    /// Twice the noise floor, but at least 20 dB under the loud speech so soft
    /// syllables in a window without pauses don't count as one.
    private static func pauseThreshold(_ samples: [Float], step: Int) -> Float {
        let levels = stride(from: step, through: samples.count, by: step)
            .map { vDSP.rootMeanSquare(samples[($0 - step)..<$0]) }
            .sorted()
        guard !levels.isEmpty else { return 0.001 }
        return max(0.001, min(levels[levels.count / 10] * 2, levels[levels.count * 9 / 10] * 0.1))
    }
}
