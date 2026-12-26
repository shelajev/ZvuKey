import AVFAudio
import Foundation
import os
import Darwin

/// The file is mapped. The budget covers capture, the decoder workspace and
/// bounded audio windows. CopeyKey retires capture before opening the decoder.
nonisolated enum KeyboardDevBudget {
    static let window = 8 * GigaAMSegments.sampleRate
    static let shortWindow = 5 * GigaAMSegments.sampleRate
    static let retention = 44 << 20

    // Trial budget: ~28 MiB of workspace plus 22 MiB for other keyboard activity.
    static func windowLimit(free: Int, pressure: Bool) -> Int {
        free >= (50 << 20) && !pressure ? window : shortWindow
    }
    static let start = (CompactUltraModel.devOnly ? 40 : 56) << 20
    static let load = (CompactUltraModel.devOnly ? 36 : 40) << 20
    static let decode = (CompactUltraModel.devOnly ? 24 : 32) << 20

    static func available() -> Int {
        #if targetEnvironment(simulator)
        // The simulator has no extension memory limit. Still exercise all
        // admission checks with injected values in the budget tests.
        return Int.max
        #else
        return Int(os_proc_available_memory())
        #endif
    }
}

/// A repair rotates the publication ID. Also invalidate on replacement or
/// modification, including same-sized replacements and changes to protection.
nonisolated private struct DevFileIdentity: Equatable {
    let path: String
    let publication: String?
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let changed: Int
    let nanos: Int

    init(_ url: URL, publication: String?) throws {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ name in
            guard let name else { return Int32(-1) }
            return lstat(name, &info)
        }) == 0,
              (info.st_mode & S_IFMT) == S_IFREG else { throw GigaAMError.integrity }
        path = url.path
        self.publication = publication
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        changed = info.st_ctimespec.tv_sec
        nanos = info.st_ctimespec.tv_nsec
    }
}

/// Whether the model may outlive a recording. One process can host several
/// keyboard controllers, so each is tracked by ID. Times come from
/// `ContinuousClock`, which keeps counting while the phone sleeps.
nonisolated struct KeyboardDevResidency: Sendable {
    static let idle: Duration = .seconds(30)
    static let pressure: Duration = .seconds(60)

    private var visible: Set<Int> = []
    private var pressureUntil: ContinuousClock.Instant?

    var isHidden: Bool { visible.isEmpty }

    mutating func show(_ keyboard: Int) { visible.insert(keyboard) }
    mutating func hide(_ keyboard: Int) { visible.remove(keyboard) }
    mutating func warn(now: ContinuousClock.Instant) { pressureUntil = now + Self.pressure }

    func underPressure(now: ContinuousClock.Instant) -> Bool {
        pressureUntil.map { now < $0 } ?? false
    }

    /// Why the model must go, or nil when it may stay.
    func refusal(free: Int, now: ContinuousClock.Instant) -> String? {
        if isHidden { return "hidden" }
        if underPressure(now: now) { return "pressure" }
        return free < KeyboardDevBudget.retention ? "memory" : nil
    }

    static func lapsed(_ deadline: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
        deadline.map { now >= $0 } ?? true
    }
}

/// All verification, mapping, recognition and teardown run serially off the
/// main actor. Only the model handle survives, never a recognition session.
actor KeyboardGigaAM {
    static let shared = KeyboardGigaAM()
    private let loadGuard: @Sendable () -> ParakeetLoadGuard
    private let copyID: @Sendable () -> String?
    /// The previous process ended mid-recording. Stay at 5 s in this one.
    private let shortOnly: Bool
    private var verified: DevFileIdentity?
    private var resident: GigaAMDecoder?
    private var expiry: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private nonisolated let residency = OSAllocatedUnfairLock(initialState: KeyboardDevResidency())

    private nonisolated var underPressure: Bool {
        residency.withLock { $0.underPressure(now: .now) }
    }

    nonisolated func memoryWarning() {
        // The actor may be decoding. Make the next window see pressure immediately.
        residency.withLock { $0.warn(now: .now) }
        Task { await self.releaseIdle() }
    }

    nonisolated func keyboardAppeared(_ id: Int) {
        residency.withLock { $0.show(id) }
    }

    /// Takes effect at once for a decode under way. An idle model goes unless
    /// another keyboard is on screen by then.
    nonisolated func keyboardDisappeared(_ id: Int) {
        residency.withLock { $0.hide(id) }
        Task { await self.releaseIfHidden() }
    }

    private func releaseIfHidden() {
        if residency.withLock({ $0.isHidden }) { releaseIdle() }
    }

    func releaseIdle() {
        expiry?.cancel()
        expiry = nil
        resident = nil
        deadline = nil
    }

    private func expireIfIdle() {
        guard !Task.isCancelled, KeyboardDevResidency.lapsed(deadline, now: .now) else { return }
        releaseIdle()
    }

    private func retainBriefly(_ model: GigaAMDecoder) {
        let end = ContinuousClock.now + KeyboardDevResidency.idle
        resident = model
        deadline = end
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            await self?.expireIfIdle()
        }
    }

    // A fresh verified copy, like a new build, gets another chance.
    init(
        guardName: String = "keyboardGigaAMDev",
        copyID: @escaping @Sendable () -> String? = { LanguageSettings().keyboardDevCopy }
    ) {
        self.copyID = copyID
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let makeGuard: @Sendable () -> ParakeetLoadGuard = {
            ParakeetLoadGuard(model: guardName, build: build + "/" + (copyID() ?? ""))
        }
        loadGuard = makeGuard
        let state = makeGuard()
        state.noteLaunch()
        shortOnly = state.hasInterruption
    }

    /// Whether a failure means the file or model is unusable until a new copy.
    nonisolated static func setsAside(_ error: any Error, personal: Bool) -> Bool {
        if error is GigaAMSessionError { return !personal }
        guard let error = error as? GigaAMError else { return false }
        switch error {
        case .load, .integrity: return true
        case .insufficientMemory: return !personal
        case .download, .decode, .noSpeech: return false
        }
    }

    nonisolated func canStart(
        available: Int = KeyboardDevBudget.available(),
        files: @autoclosure () -> GigaAMFiles? = .keyboard
    ) -> Bool {
        available >= KeyboardDevBudget.start && hasCopy(files: files())
    }

    nonisolated func hasCopy(files: GigaAMFiles? = .keyboard) -> Bool {
        guard !loadGuard().lastLoadWasInterrupted, let files else { return false }
        return GigaAMModel.developer.artifact.hasExpectedSize(files.file(.developer))
    }

    func transcribe(
        _ audio: URL,
        files: GigaAMFiles,
        report: @Sendable (String) -> Void = { _ in },
        available: @Sendable () -> Int = KeyboardDevBudget.available
    ) throws -> String {
        try Task.checkCancellation()
        let state = loadGuard()
        guard !state.lastLoadWasInterrupted else { throw GigaAMError.load }
        var completed = false
        state.begin()
        defer { state.end(loaded: completed) }
        do {
            let text = try decode(audio, path: files.file(.developer), report: report, available: available)
            completed = true
            return text
        } catch {
            // If the failure came after capture, avoid losing another phrase.
            // A silent or undecodable recording is not a model failure.
            let personal = CompactUltraModel.devOnly
            if Self.setsAside(error, personal: personal) { state.setAside() }
            // Callers only know GigaAMError. A session that didn't open is transient.
            if error is GigaAMSessionError { throw personal ? GigaAMError.decode : GigaAMError.load }
            throw error
        }
    }

    private static func ms(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }

    private func decode(_ audio: URL, path: URL, report: (String) -> Void, available: () -> Int) throws -> String {
        let personal = CompactUltraModel.devOnly
        let now = ContinuousClock.now
        var inference = Duration.zero
        var longest = Duration.zero
        var runs = 0
        var outcome = "released (failed)"
        defer {
            report("Dev total \(Self.ms(ContinuousClock.now - now))ms · infer \(Self.ms(inference))ms/\(runs)"
                + " · longest \(Self.ms(longest))ms · \(outcome)")
        }
        // An idle model may be what is using the memory. Give it up before refusing.
        if available() < KeyboardDevBudget.load {
            releaseIdle()
            guard available() >= KeyboardDevBudget.load else { throw GigaAMError.insufficientMemory }
        }
        let identity: DevFileIdentity
        do {
            identity = try DevFileIdentity(path, publication: copyID())
        } catch {
            releaseIdle()
            verified = nil
            throw error
        }
        // The retention budget applies after decoding, not to reusing a warm handle.
        if verified != identity || KeyboardDevResidency.lapsed(deadline, now: now) || underPressure {
            releaseIdle()
        }
        var cached = resident
        releaseIdle() // Disarm the previous idle timer while this recording owns the handle.
        let artifact = GigaAMModel.developer.artifact
        let needsHash = !personal || verified != identity
        if needsHash {
            verified = nil
            try artifact.verify(path)
            guard try DevFileIdentity(path, publication: copyID()) == identity else { throw GigaAMError.integrity }
        }
        try Task.checkCancellation()
        let checked = ContinuousClock.now
        if available() < KeyboardDevBudget.load {
            cached = nil
            guard available() >= KeyboardDevBudget.load else { throw GigaAMError.insufficientMemory }
        }
        let decoder = try cached ?? GigaAMDecoder(path: path, variant: artifact.variant)
        guard try DevFileIdentity(path, publication: copyID()) == identity else { throw GigaAMError.integrity }
        if personal { verified = identity }
        let loaded = ContinuousClock.now
        let check = needsHash ? "hash" : "verified cache"
        let mode = cached == nil ? "map" : "reuse"
        report("Dev \(check) \(Self.ms(checked - now))ms · \(mode) \(Self.ms(loaded - checked))ms")
        let result = try KeyboardDevAudio.transcribe(audio, windowLimit: {
            guard personal else { return KeyboardDevBudget.window }
            return KeyboardDevBudget.windowLimit(free: available(), pressure: self.shortOnly || self.underPressure)
        }, report: report) { samples in
            let free = available()
            guard free >= KeyboardDevBudget.decode else { throw GigaAMError.insufficientMemory }
            let started = ContinuousClock.now
            defer {
                let elapsed = ContinuousClock.now - started
                inference += elapsed
                longest = max(longest, elapsed)
                runs += 1
                let room = free == .max ? "n/a" : "\(free >> 20)MiB"
                report("Dev inference \(Self.ms(elapsed))ms · before \(room)")
            }
            return try decoder.recognize(samples, report: report)
        }
        try Task.checkCancellation()
        let refusal: String?
        if !personal {
            refusal = "build"
        } else if (try? DevFileIdentity(path, publication: copyID())) != identity {
            refusal = "file changed"
        } else {
            let free = available()
            refusal = residency.withLock { $0.refusal(free: free, now: .now) }
        }
        if let refusal {
            outcome = "released (\(refusal))"
        } else {
            retainBriefly(decoder)
            outcome = "retained"
        }
        return result
    }
}
