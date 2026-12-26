import Foundation

/// The extension alone can opt into this narrower plan. Leave the app download,
/// model notice, physical RAM check and the ordinary Ultra/V2 budget unchanged.
extension KeyboardParakeetPlan {
    nonisolated var compactUltraLanguage: String? {
        guard case .multilingual(let language, downloaded: true, fitsKeyboardLimit: _) = self else {
            return nil
        }
        return language
    }
}

nonisolated enum CompactUltraBudget {
    private static let mib = KeyboardParakeetBudget.megabyte
    /// Keep a normal project unchanged. A 6 GB device is a conservative fallback
    /// until the extension has reported a usable process limit.
    static var lean: Bool {
        if CompactUltraModel.devOnly { return true }
        guard CompactUltraModel.included, CompactUltraSettings().isEnabled else { return false }
        return constrained(limit: KeyboardParakeetSettings().keyboardLimit,
                           physical: ProcessInfo.processInfo.physicalMemory)
    }

    static func constrained(limit: Int?, physical: UInt64) -> Bool {
        if let limit, limit > 0 { return limit < KeyboardParakeetBudget.requiredLimit }
        return physical < (7 << 30)
    }

    static let reserve = 12 * mib
    static let captureReserve = 18 * mib

    /// Keep the ordinary path conservative. Only personal, post-capture loads
    /// that already waited for cleanup can take the measured retry path.
    static func canLoad(_ available: Int) -> Bool {
        available >= 48 * mib
    }

    static func mayRetry(previousPeakRise: Int?, pressure: Bool, purging: Bool, free: Int) -> Bool {
        guard !pressure, !purging, free >= 32 * mib else { return false }
        // Until this process has sampled a successful load + decode, budget
        // 28 MiB plus reserve. Never spend the reserve on a larger observed rise.
        let rise = previousPeakRise ?? (28 * mib)
        return rise > 0 && free - reserve >= rise
    }

    static let memoryHistoryKey = "copeyKey.memory.v1"

    /// CopeyKey can reuse a reset manager when a fresh microphone still fits.
    /// Keep the larger margin in the full keyboard profile.
    static func canRetain(
        _ available: Int, captureCost: Int = 0, recentPressure: Bool = false, extraModels: Bool = false,
        personal: Bool = false
    ) -> Bool {
        guard !recentPressure, !extraModels, available >= (personal ? 32 : 40) * mib else { return false }
        return available - reserve >= max(0, captureCost)
    }

    /// Manual language or a followed keyboard layout. Unrestricted Automatic stays nil.
    static func hint(_ explicit: String?) -> String? {
        guard let explicit else { return nil }
        switch explicit.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first {
        case "ru": return "ru"
        case "en": return "en"
        default: return nil
        }
    }

    static func script(_ text: String) -> String {
        var latin = false
        var cyrillic = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 65...90, 97...122: latin = true
            case 0x0400...0x04FF: cyrillic = true
            default: break
            }
            if latin && cyrillic { return "mixed" }
        }
        if latin { return "latin" }
        return cyrillic ? "cyrillic" : "other"
    }

    static func accepts(_ seconds: Double) -> Bool {
        seconds > 0 && seconds <= KeyboardParakeetBudget.longestAudio
    }

    /// Reserve room for frame alignment and frontend context at the right edge.
    static func needsWindows(_ seconds: Double) -> Bool { seconds > 4.8 }
}
