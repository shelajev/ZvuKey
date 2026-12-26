import Accelerate
import AVFAudio
import Foundation

/// The keyboard writes mono 16 kHz WAV. Read one bounded window at a time
/// and seek back to the split so even long recordings use the same memory.
nonisolated enum KeyboardDevAudio {
    private static let rate = GigaAMSegments.sampleRate
    private static let window = KeyboardDevBudget.window

    static func transcribe(
        _ url: URL, recover: Bool = CompactUltraModel.devOnly,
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
        let multi = recover && input.length > window
        var index = 0
        var recognized = false
        var decodeFailed = false
        while start < input.length {
            index += 1
            try Task.checkCancellation()
            let remaining = Int(input.length - start)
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
            let end = remaining <= window ? count : boundary(in: samples, limit: min(window, remaining - tail))
            let segment = samples[..<end]
            start += AVAudioFramePosition(end)
            let label = "Dev #\(index) \(end * 1000 / rate)ms"
            guard vDSP.maximumMagnitude(segment) > 0.0001 else {
                report(label + " silence")
                continue
            }
            var phrase = ""
            var failed = false
            do {
                phrase = try recognize(segment)
            } catch GigaAMError.decode where multi {
                failed = true
            }
            if multi && phrase.isEmpty {
                // Very quiet pauses can still have a nonzero noise floor.
                if !failed && vDSP.maximumMagnitude(segment) < 0.001 {
                    report(label + " quiet")
                    continue
                }
                report(label + (failed ? " decode error" : " empty"))
                try Task.checkCancellation()
                // Give edge phonemes some silence without borrowing words from
                // adjacent windows. Never exceed the original sample budget.
                let pad = min(rate / 4, (window - end) / 2)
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

    /// Prefer the middle of a pause in the second half. For continuous
    /// speech use the quietest 50 ms and leave a decodable final window.
    private static func boundary(in samples: [Float], limit: Int) -> Int {
        let step = rate / 20
        var quietest = Float.infinity
        var split = limit
        var longest = 0
        var silence = 0
        for end in stride(from: window / 2, through: limit, by: step) {
            let rms = vDSP.rootMeanSquare(samples[(end - step)..<end])
            silence = rms < 0.001 ? silence + step : 0
            if silence >= 3 * step, silence >= longest {
                longest = silence
                split = end - silence / 2
            } else if longest == 0, rms < quietest {
                quietest = rms
                split = end - step / 2
            }
        }
        return split
    }
}
