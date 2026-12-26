import CoreML
import Darwin
import FluidAudio
import Foundation

/// Standard Parakeet warms up after the first frame. Compact Ultra waits for capture to finish.
/// Both require Neural Engine placement and enough headroom, with Apple Speech as the fallback.
@MainActor
final class KeyboardParakeet {
    static let shared = KeyboardParakeet()
    private(set) var compactFailure: CompactFailure?


    struct Choice: Equatable {
        let multilingual: Bool
        /// BCP 47: the language the text goes through Hex's steps in.
        let language: String

        var directory: URL { multilingual ? SpeechModelStore.availableParakeetUltra : SpeechModelStore.parakeetV2 }
        var recognizer: DictationRecognizer {
            if compactEncoder != nil { return .compactUltra }
            return multilingual ? .parakeetUltra : .parakeetV2
        }

        let compactEncoder: URL?
        // Snapshot once for all windows, including while a cold load is in progress.
        var scriptHint: String? = nil
        var encoder: URL { compactEncoder ?? directory.appendingPathComponent(ModelNames.ASR.encoderFile) }
        var label: String {
            if compactEncoder != nil { return "parakeet-ultra-5s" }
            return multilingual ? "parakeet-ultra" : "parakeet-v2"
        }
    }

    struct Transcript {
        let text: String
        let language: SpeechLanguage
        let recognizer: DictationRecognizer?

        var logName: String? {
            guard let recognizer else { return nil }
            if recognizer == .appleSpeech, language.module == .dictation {
                return "Apple Speech (keyboard, DictationTranscriber)"
            }
            return "\(recognizer.name) (keyboard)"
        }
    }

    private struct Loaded {
        let compact: Bool
        let multilingual: Bool
        let manager: AsrManager
        let seconds: Double
        let cold: Bool
        let at: Date
    }

    private var loaded: Loaded?
    private var loadTask: Task<Void, Never>?
    /// Models that didn't load or didn't run on the Neural Engine in this process.
    private var setAside: Set<DictationRecognizer> = []
    /// Whether this process counted what the last one left running (`KeyboardParakeetKillGuard`).
    private var notedLaunch = false
    private var memoryWarnedAt: Date?
    private var isTranscribing = false
    private var releasesAfterTranscription = false
    private var lastNote = ""

    /// A load is under way (the first one compiles the model, and its footprint rises).
    var isLoading: Bool { loadTask != nil }

    /// A load past this is logged; it goes on, and Hex's row stops saying it's getting ready.
    static let loadPatience: TimeInterval = 180
    /// Evidence the model is on the Neural Engine: the keyboard's Neural Engine memory, which
    /// rose 468 MB (V2) and 607 MB (Ultra) on the iPhone 17 Pro (measured on FluidAudio 0.15.5;
    /// re-measure on a physical iPhone on 0.18.5).
    static let neuralEngineEvidence = 100 * KeyboardParakeetBudget.megabyte
    /// After a memory warning, no new load in this process for this long.
    static let reloadAfterWarning: TimeInterval = 300
    /// A load this long compiled the model: on an iPhone 17 Pro on FluidAudio 0.15.5 a load
    /// Core ML had compiled before took 0.3 s, one that compiled 11.6 s (Ultra) to 16.5 s (V2).
    static let compilingLoad: TimeInterval = 5

    private(set) var compactBusy = false
    private var cleanupTask: Task<Void, Never>?
    private var captureStartFree: Int?
    private var captureCost = 0
    private var pressureUntil: TimeInterval = 0
    private var previousPeakRise: Int?

    // Keep only numeric memory readings and fixed stage labels. The app can
    // display these without enabling typing logs or sharing dictated content.
    func sample(_ stage: String, peak: Int = 0, elapsed: TimeInterval? = nil, micCost: Int? = nil, geometry: [CGFloat] = []) {
        #if DEBUG
        guard CompactUltraModel.personal, let store = KeyboardBridge.sharedDefaults else { return }
        let m = Self.memory()
        var history = store.stringArray(forKey: CompactUltraBudget.memoryHistoryKey) ?? []
        let reading = String(format: "%@  %.2f free · %.2f used", String(describing: stage),
                             Self.mb(m.available), Self.mb(m.footprint))
        let peakText = peak > 0 ? String(format: " · %.2f peak", Self.mb(peak)) : ""
        let context = " · pid \(ProcessInfo.processInfo.processIdentifier) · views \(KeyboardViewController.liveInputViewCount)"
        let duration = elapsed.map { String(format: " · %.0f ms", $0 * 1000) } ?? ""
        let mic = micCost.map { String(format: " · %.2f mic", Self.mb($0)) } ?? ""
        let layout = geometry.isEmpty ? "" : " · top/view/window/adjust " + geometry.map { String(Int($0.rounded())) }.joined(separator: "/")
        history.append(reading + peakText + duration + mic + context + layout)
        // Dev writes a line or two per window, so a long recording needs more room.
        store.set(Array(history.suffix(CompactUltraModel.devOnly ? 60 : 24)), forKey: CompactUltraBudget.memoryHistoryKey)
        #endif
    }

    func trimForCompact() async {
        await Task.detached(priority: .userInitiated) {
            _ = malloc_zone_pressure_relief(nil, 0)
        }.value
    }

    func beginCompactCapture(free: Int) {
        sample(loaded?.compact == true ? "Capture resident" : "Capture")
        captureStartFree = free
        captureCost = 0
    }

    func finishCompactCapture() {
        captureStartFree = nil
    }

    /// Called only on an idle, memory-blocked route. Never start a microphone
    /// here or interfere with another controller's active capture or load.
    func recoverIdleHeadroom() async {
        guard !Task.isCancelled, !compactBusy, !isTranscribing, !KeyboardLocalDictation.microphoneInUse else { return }
        pressureUntil = ProcessInfo.processInfo.systemUptime + 60
        if loaded?.compact == true { release(reason: "reserve next microphone") }
        await cleanupTask?.value
    }

    static var usesCompactUltra: Bool {
        CompactUltraModel.included && CompactUltraSettings().isEnabled && choice()?.compactEncoder != nil
    }

    static func choice() -> Choice? {
        guard !CompactUltraModel.devOnly else { return nil }
        let plan = KeyboardParakeetPlan.current()
        if let language = plan.compactUltraLanguage, let encoder = CompactUltraSettings().encoder(for: plan) {
            let preference = LanguageSettings().compactDictationPreference
            let hint = CompactUltraBudget.hint(preference)
            return Choice(
                multilingual: true, language: hint == nil ? language : (preference ?? language),
                compactEncoder: encoder, scriptHint: hint
            )
        }
        guard !CompactUltraModel.personal else { return nil }
        guard let picked = plan.modelChoice else { return nil }
        return Choice(multilingual: picked.model.isMultilingual, language: picked.language, compactEncoder: nil)
    }

    /// After the keyboard's first frame and launch work: notes the keyboard's memory limit for
    /// Hex's download, then loads the model it would use, off the main thread, when it fits.
    /// `memoryWarned`: iOS warned the keyboard's view controller about memory since it opened.
    func warmUp(memoryWarned: Bool = false, afterCapture: Bool = false, trimmed: Bool = false) {
        guard !CompactUltraModel.devOnly else { return }
        guard compactBusy == afterCapture else { return }
        let measured = Self.memory()
        if measured.available > 0 {
            KeyboardParakeetSettings().recordKeyboardLimit(measured.footprint + measured.available)
        }
        if !notedLaunch {
            notedLaunch = true
            KeyboardParakeetKillGuard.noteLaunch()
        }
        // Never load Parakeet alongside the Labs 14-language model inside the keyboard extension.
        if KeyboardCohereNano.wantsTakeover() {
            releaseForOtherModel()
            return
        }
        // No model for this keyboard (`KeyboardParakeetPlan`): Hex reads the same plan and says
        // why itself (a limit under 131 MB, another language, nothing downloaded).
        guard let choice = Self.choice() else {
            // Leave room for Apple Speech when English only has no cached V2.
            if loaded?.compact == true || LanguageSettings().englishOnly { releaseForOtherModel() }
            return
        }
        let compact = choice.compactEncoder != nil
        guard !afterCapture || compact else { return }
        if !compact, loaded?.compact == true { releaseForOtherModel() }
        if compact && !afterCapture {
            if loaded?.compact == false || loadTask != nil { releaseForOtherModel() }
            return
        }
        let settings = KeyboardParakeetSettings()
        if loaded?.multilingual == choice.multilingual, loaded?.compact == compact,
           !(CompactUltraModel.personal && settings.purgesCompiled) {
            // Still loaded: say so again if Hex cleared it (the switch turned off and on).
            if settings.keyboardState?.state != .ready {
                settings.setKeyboardState(.ready, multilingual: choice.multilingual)
            }
            return
        }
        // Try again in Hex, or a model Hex removed: what didn't load in this process may load now.
        if settings.purgesCompiled {
            setAside.removeAll()
            KeyboardParakeetKillGuard.forget()
        }
        // A load or transcription of this model ended the keyboard twice in a row: loading it
        // again would most likely end it again, and iOS would show the system keyboard each time.
        if KeyboardParakeetKillGuard.isSetAside(multilingual: choice.multilingual, compact: compact) {
            note("parakeet: \(choice.label) set aside, it ended the keyboard twice in a row \(Self.memory())")
            settings.setKeyboardState(.unavailable, multilingual: choice.multilingual, reason: .loadFailed)
            return
        }
        // A load in flight said `.preparing`; one set aside said why when it was.
        guard loadTask == nil, !setAside.contains(choice.recognizer) else { return }
        // iOS warned this keyboard about memory (this view controller, or within
        // `reloadAfterWarning`): no load, and the page says so rather than what an older
        // keyboard last said.
        if memoryWarned || memoryWarnedAt.map({ Date().timeIntervalSince($0) < Self.reloadAfterWarning }) == true {
            note("parakeet: \(choice.label) not loaded after a memory warning")
            settings.setKeyboardState(.unavailable, multilingual: choice.multilingual, reason: .shortOfMemory)
            return
        }
        let memory = Self.memory()
        let retry = compact && trimmed && afterCapture && CompactUltraModel.personal &&
            CompactUltraBudget.mayRetry(
                previousPeakRise: previousPeakRise, pressure: ProcessInfo.processInfo.systemUptime < pressureUntil,
                purging: settings.purgesCompiled, free: memory.available
            )
        let fits = compact ? (CompactUltraBudget.canLoad(memory.available) || retry)
            : KeyboardParakeetBudget.allowsLoad(footprint: memory.footprint, available: memory.available)
        guard fits else {
            note("parakeet: \(choice.label) not loaded, short of memory \(memory)")
            if compact {
                compactFailure = .memory
                sample("Load blocked")
            }
            // What was free goes with it, for Settings' line; it stays on the iPhone.
            settings.setKeyboardState(
                .unavailable, multilingual: choice.multilingual, reason: .shortOfMemory, free: memory.available
            )
            return
        }
        guard Self.hasNeuralEngine else {
            note("parakeet: no Neural Engine here")
            setAside.insert(choice.recognizer)
            settings.setKeyboardState(.unavailable, multilingual: choice.multilingual, reason: .noNeuralEngine)
            return
        }
        if loaded != nil { release(reason: "language changed") }
        // Hex removed the model the person switched away from: its compiled copy goes too.
        if settings.purgesCompiled {
            settings.purgesCompiled = false
            Self.purgeCompiledModels()
        }
        settings.setKeyboardState(.preparing, multilingual: choice.multilingual)
        KeyboardProbeLog.shared.write("parakeet: loading \(choice.label) \(memory)")
        let started = Date()
        let checksPlanFirst = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
        let loads = KeyboardParakeetKillGuard.loads(multilingual: choice.multilingual, compact: compact)
        loads.begin()
        loadTask = Task { [weak self] in
            var loadedOK = false
            defer { loads.end(loaded: loadedOK) }
            let precheckedPlan = checksPlanFirst ? await Self.plansNeuralEngine(choice) : nil
            if Task.isCancelled { return }
            if let precheckedPlan, !precheckedPlan {
                guard let self else { return }
                self.loadTask = nil
                setAside.insert(choice.recognizer)
                settings.setKeyboardState(.unavailable, multilingual: choice.multilingual, reason: .notOnNeuralEngine)
                KeyboardProbeLog.shared.write("parakeet: \(choice.label) not on the Neural Engine \(Self.memory())")
                return
            }
            let neuralBefore = Self.memory().neural
            do {
                let manager = try await Self.load(choice)
                let after = Self.memory()
                guard let self, !Task.isCancelled,
                      self.memoryWarnedAt.map({ $0 < started }) ?? true else {
                    await manager.cleanup()
                    return
                }
                let onEngine: Bool
                if let precheckedPlan {
                    onEngine = precheckedPlan
                } else if after.neural - neuralBefore >= Self.neuralEngineEvidence {
                    onEngine = true
                } else if after.neural == 0 {
                    // Release the 4 loaded models BEFORE inspecting MLComputePlan so the encoder
                    // is never resident twice in the 60 MB keyboard extension.
                    await manager.cleanup()
                    if await Self.plansNeuralEngine(choice), !Task.isCancelled,
                       self.memoryWarnedAt.map({ $0 < started }) ?? true {
                        let reloaded = try await Self.load(choice)
                        guard !Task.isCancelled, self.memoryWarnedAt.map({ $0 < started }) ?? true else {
                            await reloaded.cleanup()
                            return
                        }
                        self.loadTask = nil
                        let seconds = Date().timeIntervalSince(started)
                        let cold = seconds >= Self.compilingLoad
                        loaded = Loaded(
                            compact: compact, multilingual: choice.multilingual, manager: reloaded,
                            seconds: seconds, cold: cold, at: Date()
                        )
                        loadedOK = true
                        settings.recordKeyboardLoad(multilingual: choice.multilingual, compact: compact)
                        return
                    }
                    onEngine = false
                } else {
                    onEngine = false
                }
                guard !Task.isCancelled else { return }
                self.loadTask = nil
                let seconds = Date().timeIntervalSince(started)
                guard onEngine else {
                    await manager.cleanup()
                    setAside.insert(choice.recognizer)
                    settings.setKeyboardState(.unavailable, multilingual: choice.multilingual, reason: .notOnNeuralEngine)
                    KeyboardProbeLog.shared.write("parakeet: \(choice.label) not on the Neural Engine \(Self.memory())")
                    return
                }
                let cold = seconds >= Self.compilingLoad
                loaded = Loaded(
                    compact: compact, multilingual: choice.multilingual, manager: manager,
                    seconds: seconds, cold: cold, at: Date()
                )
                loadedOK = true
                settings.recordKeyboardLoad(multilingual: choice.multilingual, compact: compact)
                KeyboardProbeLog.shared.write(
                    "parakeet: \(choice.label) loaded in \(String(format: "%.1f", seconds)) s (\(cold ? "cold" : "warm")) \(after)"
                )
            } catch is CancellationError {
                // A switch may already have started the next model's load.
                if !Task.isCancelled { self?.loadTask = nil }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.loadTask = nil
                setAside.insert(choice.recognizer)
                settings.setKeyboardState(.unavailable, multilingual: choice.multilingual, reason: .loadFailed)
                KeyboardProbeLog.shared.write("parakeet: \(choice.label) didn't load: \(error) \(Self.memory())")
            }
        }
        if compact { return } // The requesting transcription awaits this load.
        // A load still going isn't one the keyboard can't use, so it's only logged. It used to
        // say `.unavailable`: a keyboard suspended mid-load that came back after 3 minutes said
        // so seconds before the load finished.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.loadPatience))
            guard let self, self.loadTask != nil, self.loaded == nil else { return }
            KeyboardProbeLog.shared.write("parakeet: \(choice.label) still loading after \(Int(Self.loadPatience)) s")
        }
    }

    /// Transcribes `url` with the loaded model, or returns nil for Apple's speech recognition
    /// (with the reason in the probe log): the experiment off, the model not loaded yet, another
    /// transcription running, a recording longer than `KeyboardParakeetBudget.longestAudio` or
    /// without the room it needs, nothing heard, or an error.
    func transcribe(_ url: URL, audioSeconds: Double) async -> Transcript? {
        compactFailure = nil
        guard let choice = Self.choice(), !compactBusy else { return nil }
        guard choice.compactEncoder != nil else {
            return await decode(url, audioSeconds: audioSeconds, choice: choice)
        }
        guard !isTranscribing, !KeyboardLocalDictation.microphoneInUse else { return nil }
        guard CompactUltraBudget.accepts(audioSeconds) else {
            if loaded?.compact == true {
                release(reason: "outside compact duration")
                await cleanupTask?.value
            }
            return nil
        }
        compactBusy = true
        defer { compactBusy = false }
        await cleanupTask?.value
        if CompactUltraBudget.lean {
            await RussianGrammar.shared.waitForIdle()
        }
        let turnStart = ProcessInfo.processInfo.systemUptime
        let loading = loaded?.compact != true || (CompactUltraModel.personal && KeyboardParakeetSettings().purgesCompiled)
        let peakSampler = loading && CompactUltraModel.personal && _isDebugAssertConfiguration() ? FootprintPeak() : nil
        var base = 0
        if loading {
            await loadCompactAfterCapture(choice) {
                base = Self.memory().footprint
                peakSampler?.start()
            }
        } else if CompactUltraModel.personal,
                  Self.memory().available < KeyboardParakeetBudget.transcribeHeadroom(audioSeconds: audioSeconds) {
            // Let capture buffers retire before the normal duration-dependent decode check.
            await trimForCompact()
            try? await Task.sleep(for: .milliseconds(350))
        }
        guard !Task.isCancelled, Self.choice() == choice, !KeyboardLocalDictation.microphoneInUse else {
            _ = peakSampler?.stop()
            releaseForOtherModel()
            await cleanupTask?.value
            return nil
        }
        KeyboardProbeLog.shared.write("compact Ultra before decode \(Self.memory())")
        let result = await decode(url, audioSeconds: audioSeconds, choice: choice)
        if let peakSampler {
            let peak = peakSampler.stop()
            if result != nil, !Task.isCancelled, base > 0, peak > base {
                previousPeakRise = max(previousPeakRise ?? 0, peak - base)
            }
            if result != nil { sample("Load + decode", peak: peak, elapsed: ProcessInfo.processInfo.systemUptime - turnStart) }
        } else if !loading, result != nil {
            sample("Reused", elapsed: ProcessInfo.processInfo.systemUptime - turnStart)
        }
        if CompactUltraModel.personal, result != nil,
           Self.memory().available < 40 * KeyboardParakeetBudget.megabyte {
            await trimForCompact()
        }
        let lean = CompactUltraBudget.lean
        // Downloaded, paused packs cost no inference workspace. English review,
        // when enabled, can still open the typing decoder immediately after us.
        let extraModels = lean && !CompactUltraModel.personal && RussianReviewSettings().mode?.englishSpelling == true
        let personal = CompactUltraModel.personal
        let constrained = personal || lean
        let keep = loaded?.compact == true && CompactUltraBudget.canRetain(
            Self.memory().available, captureCost: constrained ? captureCost : 0,
            recentPressure: constrained && ProcessInfo.processInfo.systemUptime < pressureUntil,
            extraModels: extraModels || (personal && KeyboardParakeetSettings().purgesCompiled),
            personal: personal
        )
        if result == nil || Task.isCancelled || !keep {
            release(reason: "compact turn complete")
            await cleanupTask?.value
            if CompactUltraModel.personal { await trimForCompact() }
            sample("Released", micCost: captureCost)
        } else {
            sample("Retained", micCost: captureCost)
        }
        KeyboardProbeLog.shared.write("compact Ultra retained=\(loaded?.compact == true) \(Self.memory())")
        return result
    }

    private func loadCompactAfterCapture(_ choice: Choice, beforeLoad: @MainActor () -> Void) async {
        guard loadTask == nil else { return }
        if loaded != nil {
            release(reason: "switch to compact Ultra")
            await cleanupTask?.value
        }
        // Let the stopped WebKit view retire before compiling the encoder.
        try? await Task.sleep(for: .milliseconds(350))
        let trimmed = !CompactUltraBudget.canLoad(Self.memory().available)
        if trimmed {
            sample("Before trim")
            if CompactUltraModel.personal {
                KeyboardNeuralLM.shared.yieldForDictation()
                await KeyboardNeuralLM.shared.waitForRelease()
                await trimForCompact()
            }
            try? await Task.sleep(for: .milliseconds(650))
            sample("After trim")
        }
        guard !Task.isCancelled, Self.choice() == choice,
              !KeyboardLocalDictation.microphoneInUse else { return }
        beforeLoad()
        warmUp(afterCapture: true, trimmed: trimmed)
        if let pending = loadTask {
            let start = ProcessInfo.processInfo.systemUptime
            while loadTask != nil {
                let timedOut = ProcessInfo.processInfo.systemUptime - start > 90
                if Task.isCancelled || timedOut || Self.memory().available < CompactUltraBudget.reserve {
                    releaseForOtherModel()
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            await pending.value
        }
    }

    func shedCompactModelIfNeeded() {
        guard captureStartFree != nil || loaded?.compact == true else { return }
        let free = Self.memory().available
        if let start = captureStartFree, free > 0 {
            captureCost = max(captureCost, start - free)
        }
        guard free < CompactUltraBudget.captureReserve else { return }
        pressureUntil = ProcessInfo.processInfo.systemUptime + 60
        guard loaded?.compact == true, !isTranscribing else { return }
        sample("Mic pressure", micCost: captureCost)
        release(reason: "compact capture pressure")
    }

    private func decode(_ url: URL, audioSeconds: Double, choice: Choice) async -> Transcript? {
        let before = Self.memory()
        func fallback(_ reason: String) -> Transcript? {
            KeyboardProbeLog.shared.write("parakeet: decode declined (\(reason)) audio=\(String(format: "%.1f", audioSeconds)) s \(before)")
            return nil
        }
        let compact = choice.compactEncoder != nil
        guard let loaded, loaded.multilingual == choice.multilingual, loaded.compact == compact else {
            return fallback(loadTask != nil ? "\(choice.label) still loading" : "\(choice.label) not loaded")
        }
        guard !isTranscribing else { return fallback("another transcription running") }
        // Recordings past the keyboard's 90 s Parakeet cap hand over to Apple's speech recognition.
        guard audioSeconds <= KeyboardParakeetBudget.longestAudio else {
            return fallback("longer than \(Int(KeyboardParakeetBudget.longestAudio)) s")
        }
        let fits = compact
            ? before.available >= KeyboardParakeetBudget.transcribeHeadroom(audioSeconds: audioSeconds)
            : KeyboardParakeetBudget.allowsTranscription(
                footprint: before.footprint, available: before.available, audioSeconds: audioSeconds
            )
        guard fits else {
            if compact {
                compactFailure = .memory
                sample("Decode blocked")
            }
            return fallback("short of memory for \(String(format: "%.0f", audioSeconds)) s of audio")
        }
        isTranscribing = true
        let runs = KeyboardParakeetKillGuard.loads(multilingual: choice.multilingual, compact: loaded.compact)
        runs.begin()
        var ranOK = false
        defer {
            runs.end(loaded: ranOK)
            isTranscribing = false
            if releasesAfterTranscription {
                releasesAfterTranscription = false
                release(reason: "memory warning")
            }
        }
        let sampler = FootprintPeak()
        sampler.start()
        let started = Date()
        do {
            let manager = loaded.manager
            if compact {
                KeyboardProbeLog.shared.write("compact Ultra requested script=\(choice.scriptHint ?? "auto")")
            }
            let result = try await KeyboardParakeetLoader.transcribe(
                manager, file: url, seconds: audioSeconds, compact: compact,
                scriptHint: choice.scriptHint
            )
            try Task.checkCancellation()
            ranOK = true
            let seconds = Date().timeIntervalSince(started)
            let peak = sampler.stop()
            if compact { sample("Decoded", peak: peak) }
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                if compact { compactFailure = .silent }
                return fallback("\(choice.label) heard nothing")
            }
            KeyboardProbeLog.shared.write(String(
                format: "parakeet: dictation engine=%@ limit=%.0f MB footprint before=%.1f MB peak=%.1f MB load=%.1f s (%@, %.0f s ago) transcribe=%.2f s audio=%.1f s neural=%.0f MB",
                choice.label, Self.mb(before.footprint + before.available), Self.mb(before.footprint), Self.mb(peak),
                loaded.seconds, loaded.cold ? "cold" : "warm", Date().timeIntervalSince(loaded.at), seconds, audioSeconds,
                Self.mb(Self.memory().neural)
            ))
            return Transcript(
                text: text,
                language: SpeechLanguage(locale: Locale(identifier: choice.language), module: .speech),
                recognizer: choice.recognizer
            )
        } catch {
            _ = sampler.stop()
            return fallback("\(choice.label) failed: \(error)")
        }
    }

    /// iOS warned the keyboard about memory: the model goes, now or once its transcription
    /// ends, and no new load starts in this process for `reloadAfterWarning`.
    func handleMemoryWarning() {
        previousPeakRise = nil
        sample("iOS warning")
        pressureUntil = ProcessInfo.processInfo.systemUptime + Self.reloadAfterWarning
        memoryWarnedAt = Date()
        if let inFlight = loadTask {
            loadTask = nil
            inFlight.cancel()
            if KeyboardParakeetSettings().isEnabled, let choice = Self.choice() {
                KeyboardParakeetSettings().setKeyboardState(.unavailable, multilingual: choice.multilingual, reason: .shortOfMemory)
            }
            KeyboardProbeLog.shared.write("parakeet: load cancelled for a memory warning \(Self.memory())")
        }
        guard loaded != nil else { return }
        if isTranscribing {
            releasesAfterTranscription = true
        } else {
            release(reason: "memory warning")
        }
    }

    /// Unloads Parakeet when another in-keyboard speech model takes over.
    func releaseForOtherModel() {
        if let inFlight = loadTask {
            loadTask = nil
            inFlight.cancel()
        }
        guard loaded != nil else { return }
        if isTranscribing {
            releasesAfterTranscription = true
        } else {
            release(reason: "another speech model active")
        }
    }

    private func release(reason: String) {
        guard let current = loaded else { return }
        loaded = nil
        cleanupTask = Task { await current.manager.cleanup() }
        if KeyboardParakeetSettings().isEnabled {
            KeyboardParakeetSettings().setKeyboardState(nil)
        }
        KeyboardProbeLog.shared.write("parakeet: released (\(reason)) \(Self.memory())")
    }

    private func note(_ message: String) {
        guard message != lastNote else { return }
        lastNote = message
        KeyboardProbeLog.shared.write(message)
    }

    /// Removes Core ML's compiled copies in the keyboard's Caches (`com.apple.e5rt.e5bundlecache`,
    /// 234 MB for English's model on an iPhone 17 Pro), once Hex removed the model the person
    /// switched away from (`KeyboardParakeetSettings.purgesCompiled`). Only before a load, with
    /// nothing loaded: the picked model compiles again (12 to 17 s, Apple's speech recognition
    /// meanwhile). The Neural Engine's own cache is iOS's (`com.apple.aned`), out of reach.
    nonisolated static func purgeCompiledModels() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var folders = [caches.appendingPathComponent("com.apple.e5rt.e5bundlecache", isDirectory: true)]
        if let bundle = Bundle.main.bundleIdentifier {
            folders.append(caches.appendingPathComponent(bundle, isDirectory: true)
                .appendingPathComponent("com.apple.e5rt.e5bundlecache", isDirectory: true))
        }
        for folder in folders where FileManager.default.fileExists(atPath: folder.path) {
            let removed = (try? FileManager.default.removeItem(at: folder)) != nil
            KeyboardProbeLog.shared.write("parakeet: compiled copies \(removed ? "removed" : "not removed") at \(folder.lastPathComponent)")
        }
    }

    // MARK: - Loading

    private nonisolated static func load(_ choice: Choice) async throws -> AsrManager {
        try await KeyboardParakeetLoader.load(
            directory: choice.directory, multilingual: choice.multilingual, compactEncoder: choice.compactEncoder
        )
    }

    nonisolated private static var hasNeuralEngine: Bool {
        MLModel.availableComputeDevices.contains { device in
            if case .neuralEngine = device { return true }
            return false
        }
    }

    /// Whether Core ML puts most of the encoder's work on the Neural Engine.
    nonisolated private static func plansNeuralEngine(_ choice: Choice) async -> Bool {
        let configuration = AsrModels.defaultConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        guard let plan = try? await MLComputePlan.load(
            contentsOf: choice.encoder,
            configuration: configuration
        ), case .program(let program) = plan.modelStructure else { return false }
        var neural = 0.0
        var total = 0.0
        func walk(_ block: MLModelStructure.Program.Block) {
            for operation in block.operations {
                let weight = plan.estimatedCost(of: operation)?.weight ?? 0
                total += weight
                if case .neuralEngine = plan.deviceUsage(for: operation)?.preferred { neural += weight }
                operation.blocks.forEach(walk)
            }
        }
        program.functions.values.forEach { walk($0.block) }
        return total > 0 && neural / total >= 0.5
    }

    // MARK: - Memory

    struct Memory: CustomStringConvertible {
        let footprint: Int
        let available: Int
        /// The Neural Engine's memory for this process, outside the footprint iOS limits.
        let neural: Int

        var description: String {
            String(
                format: "[limit %.0f MB, footprint %.1f MB, available %.1f MB, neural %.0f MB]",
                KeyboardParakeet.mb(footprint + available), KeyboardParakeet.mb(footprint),
                KeyboardParakeet.mb(available), KeyboardParakeet.mb(neural)
            )
        }
    }

    nonisolated static func memory() -> Memory {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return Memory(footprint: 0, available: os_proc_available_memory(), neural: 0) }
        return Memory(
            footprint: Int(info.phys_footprint),
            available: os_proc_available_memory(),
            neural: Int(info.ledger_tag_neural_nofootprint + info.ledger_tag_neural_nofootprint_compressed)
        )
    }

    nonisolated static func mb(_ bytes: Int) -> Double {
        Double(bytes) / Double(KeyboardParakeetBudget.megabyte)
    }
}

/// The highest footprint while a transcription runs, sampled every 20 ms.
nonisolated final class FootprintPeak: @unchecked Sendable {
    private let lock = NSLock()
    private var peak = 0
    private var timer: DispatchSourceTimer?

    func start() {
        #if DEBUG
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            self?.record(KeyboardParakeet.memory().footprint)
        }
        timer.resume()
        self.timer = timer
        #else
        record(KeyboardParakeet.memory().footprint)
        #endif
    }

    private func record(_ footprint: Int) {
        lock.withLock { peak = max(peak, footprint) }
    }

    func stop() -> Int {
        timer?.cancel()
        timer = nil
        record(KeyboardParakeet.memory().footprint)
        return lock.withLock { peak }
    }
}

/// Compact-only failures are visible and never trigger a second recognizer.
nonisolated enum CompactFailure: Error {
    case setup, memory, duration, silent, unavailable

    var instruction: String {
        switch self {
        case .setup: "Open CopeyKey → Repair Compact Ultra."
        case .memory: "Low memory. Switch keyboards and back, then retry."
        case .duration: "Try a shorter recording in the keyboard."
        case .silent: "No words heard. Check the layout and try again."
        case .unavailable: "Ultra stopped. Open CopeyKey → Repair Compact Ultra."
        }
    }
}

@available(iOS 26.0, *)
enum KeyboardTranscription {
    @MainActor static func transcribe(
        _ url: URL, hints: [String], audioSeconds: Double, astra: String? = nil,
        keyboardHints: Bool = false, devLanguage: String? = nil,
        learned: [DictationCorrection] = [], correctionScript: String? = nil
    ) async throws -> KeyboardParakeet.Transcript {
        try Task.checkCancellation()
        if CompactUltraModel.devOnly {
            guard let devLanguage, LanguageSettings().keyboardDevEnabled, let files = GigaAMFiles.keyboard else {
                throw GigaAMError.load
            }
            let monitor = KeyboardParakeet.shared
            let start = Date()
            await monitor.trimForCompact()
            if KeyboardDevBudget.available() < KeyboardDevBudget.load {
                await KeyboardGigaAM.shared.releaseIdle()
                try await Task.sleep(for: .milliseconds(350))
                await monitor.trimForCompact()
            }
            try Task.checkCancellation()
            monitor.sample("Dev Q8 audio \(Int(audioSeconds * 1000))ms · trim \(Int(Date().timeIntervalSince(start) * 1000))ms")
            let peak = FootprintPeak()
            peak.start()
            var success = false
            defer {
                monitor.sample(success ? "Dev Q8 done" : "Dev Q8 failed", peak: peak.stop(),
                               elapsed: Date().timeIntervalSince(start))
            }
            let text = try await KeyboardGigaAM.shared.transcribe(url, files: files, report: { event in
                #if DEBUG
                Task { @MainActor in KeyboardParakeet.shared.sample(event) }
                #endif
            })
            try Task.checkCancellation()
            let language = SpeechLanguage(locale: Locale(identifier: devLanguage), module: .speech)
            noteLanguage(language)
            success = true
            return .init(text: text, language: language, recognizer: .gigaAMDev)
        }
        if CompactUltraModel.personal {
            guard KeyboardParakeet.usesCompactUltra else { throw CompactFailure.setup }
            guard CompactUltraBudget.accepts(audioSeconds) else { throw CompactFailure.duration }
            let decoder = KeyboardParakeet.shared
            #if COPEY_LEARNED
            let settings = TypingJournalSettings()
            let script = KeyboardParakeet.choice()?.scriptHint
            let allow = settings.isEnabled && settings.biasEnabled && !settings.isIncognito && script == correctionScript
            let bias = CopeyWordBias(script: script ?? "", pairs: allow ? learned.map {
                ($0.heard, $0.meant, $0.observations)
            } : [])
            let result = await CopeyWordBias.$current.withValue(bias.count > 0 ? bias : nil) {
                await decoder.transcribe(url, audioSeconds: audioSeconds)
            }
            #else
            let result = await decoder.transcribe(url, audioSeconds: audioSeconds)
            #endif
            try Task.checkCancellation()
            guard let result, result.recognizer == .compactUltra else {
                if let failure = decoder.compactFailure { throw failure }
                if KeyboardParakeetSettings().unavailableReason == .shortOfMemory { throw CompactFailure.memory }
                throw CompactFailure.unavailable
            }
            noteLanguage(result.language)
            return result
        }
        if let astra {
            let settings = LanguageSettings()
            let locale = settings.effectiveDictationLanguage ?? settings.wantedDictationLanguage() ?? "en-US"
            let language = SpeechLanguage(locale: Locale(identifier: locale), module: .speech)
            noteLanguage(language)
            return .init(text: astra, language: language, recognizer: nil)
        }
        if let devLanguage {
            guard LanguageSettings().keyboardDevEnabled, let files = GigaAMFiles.keyboard else {
                throw GigaAMError.load
            }
            let text = try await KeyboardGigaAM.shared.transcribe(url, files: files)
            try Task.checkCancellation()
            let language = SpeechLanguage(locale: Locale(identifier: devLanguage), module: .speech)
            noteLanguage(language)
            return .init(text: text, language: language, recognizer: .gigaAMDev)
        }
        if CohereNanoSettings().isEnabled,
           let cohere = await KeyboardCohereNano.shared.transcribe(url, audioSeconds: audioSeconds) {
            noteLanguage(cohere.language)
            return cohere
        }
        if let parakeet = await KeyboardParakeet.shared.transcribe(url, audioSeconds: audioSeconds) {
            noteLanguage(parakeet.language)
            return parakeet
        }
        try Task.checkCancellation()
        let started = Date()
        let (text, language) = try await KeyboardSpeech.transcribe(url, hints: hints, keyboardHints: keyboardHints)
        if KeyboardParakeetSettings().isEnabled {
            KeyboardProbeLog.shared.write(String(
                format: "parakeet: dictation engine=apple transcribe=%.2f s audio=%.1f s %@",
                Date().timeIntervalSince(started), audioSeconds, KeyboardParakeet.memory().description
            ))
        }
        noteLanguage(language)
        return .init(text: text, language: language, recognizer: .appleSpeech)
    }

    /// For Settings' Translate what I say, which checks the pair the keyboard translates.
    private static func noteLanguage(_ language: SpeechLanguage) {
        DictationTranslationSettings().noteKeyboardDictation(in: language.identifier, languages: LanguageSettings())
    }
}
