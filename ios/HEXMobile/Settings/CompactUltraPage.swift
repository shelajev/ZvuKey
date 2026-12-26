import SwiftUI
import AVFAudio

@MainActor @Observable
final class CompactUltraDownload {
    static let shared = CompactUltraDownload()

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    private(set) var progress: Double?
    private(set) var message: String?
    private(set) var installed = false
    private(set) var hasFiles = false
    private(set) var enabled = false
    private let installer: CompactUltraInstaller
    private let settings: CompactUltraSettings

    init(installer: CompactUltraInstaller = .init(), settings: CompactUltraSettings = .init()) {
        self.installer = installer
        self.settings = settings
        refresh()
    }

    func refresh() {
        installed = CompactUltraModel.installedEncoder(in: installer.root) != nil
            && (!CompactUltraModel.personal || installer.hasSupport)
        hasFiles = [installer.target, installer.staging].contains { FileManager.default.fileExists(atPath: $0.path) }
        enabled = settings.isEnabled
    }

    func setEnabled(_ value: Bool) {
        guard !value || (installed && task == nil) else { return }
        settings.isEnabled = value
        refresh()
    }

    func start(cellular: Bool, repair: Bool = false) {
        guard task == nil, !installed || repair else { return }
        setEnabled(false)
        message = nil
        progress = 0
        let id = UUID()
        generation = id
        task = Task { [self] in
            defer {
                progress = nil
                task = nil
                refresh()
            }
            do {
                let report: @Sendable (Double) -> Void = { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.generation == id, let current = self.progress else { return }
                        self.progress = max(current, fraction)
                    }
                }
                let needsEncoder = CompactUltraModel.installedEncoder(in: installer.root) == nil
                let split = CompactUltraModel.personal ? (needsEncoder ? 0.058 : 1.0) : 0
                if CompactUltraModel.personal {
                    SpeechModelStore.prepareRoot()
                    try await installer.installSupport(cellular: cellular) { report(split * $0) }
                }
                if needsEncoder {
                    try await installer.download(cellular: cellular) { report(split + (1 - split) * $0) }
                }
                try Task.checkCancellation()
                refresh()
                if CompactUltraModel.personal && installed { settings.isEnabled = true }
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case CompactUltraInstaller.Failure.space, CocoaError.fileWriteOutOfSpace:
                    message = String(localized: "Free up 2 GB and try again.")
                case CompactUltraInstaller.Failure.integrity, is CleanupV3Archive.ArchiveError:
                    message = String(localized: "The encoder failed verification. Download it again.")
                case is URLError:
                    message = String(localized: "Download interrupted. Check your connection and try again.")
                default:
                    message = String(localized:
                        "Compact Ultra could not load. Check storage and retry on Wi-Fi.")
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    func remove() {
        guard task == nil else { return }
        setEnabled(false)
        message = nil
        do {
            try installer.remove()
        } catch {
            message = String(localized: "Couldn’t remove Compact Ultra. Try again.")
        }
        refresh()
    }
}

struct CompactUltraRow: View {
    let dictation: DictationController
    private let download = CompactUltraDownload.shared
    @State private var open = SettingsSnapshotFixture.scene?.hasPrefix("settings-dictation-compact") == true

    var body: some View {
        SettingsCard {
            Button {
                open = true
            } label: {
                SettingsLinkLabel(
                    title: "Compact Ultra",
                    detail: download.enabled ? String(localized: "Experiment on") : String(localized: "Experimental"),
                    icon: "waveform"
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("dictation.compactUltra")
        }
        .navigationDestination(isPresented: $open) {
            CompactUltraPage(dictation: dictation, download: download)
        }
    }
}

struct CompactUltraPage: View {
    let dictation: DictationController
    let download: CompactUltraDownload
    @State private var confirmRemoval = false
    @Environment(\.scenePhase) private var scenePhase

    private var requirement: String? {
        guard #available(iOS 26.0, *), KeyboardParakeetSettings.fits() else {
            return String(localized: "Requires iOS 26 or later and an iPhone with at least 6 GB of RAM.")
        }
        let group = KeyboardBridge.appGroup
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil else {
            return String(localized: "The app and keyboard need a shared App Group.")
        }
        if dictation.speechDeferred { return String(localized: "Finish speech setup in Dictation first.") }
        if dictation.englishOnly || LanguageSettings().englishOnly {
            return String(localized: "Turn off English only in Dictation.")
        }
        if dictation.engine.isGigaAM || LanguageSettings().gigaAMChoice() != nil {
            return String(localized: "In Dictation → Russian and English, choose Standard speech models.")
        }
        if CohereNanoSettings().isEnabled || TwoLanguageDictationSettings().isEnabled || AstraDictation().isEnabled {
            return String(localized:
                "Compact Ultra can’t run alongside two-language dictation, Cohere or remote dictation.")
        }
        if !KeyboardParakeetSettings().isOn || SpeechModelChoice.current != .multilingual {
            return String(localized: "In Dictation, turn on Speech model in keyboard and choose Parakeet Ultra.")
        }
        guard MultilingualParakeetSettings().language() != nil else {
            return String(localized: "Choose a language supported by Parakeet Ultra, such as Russian or English.")
        }
        guard SpeechModelStore.isComplete(SpeechModelStore.availableParakeetUltra) else {
            return String(localized: "Wait for the regular Parakeet Ultra download to finish in Dictation.")
        }
        return nil
    }

    var body: some View {
        SettingsPageScaffold(title: "Compact Ultra") {
            note("""
            Compact Ultra splits speech into overlapping five-second windows to fit a smaller \
            keyboard memory limit.
            """)
            SettingsCard {
                if download.installed {
                    Toggle(isOn: Binding(get: { download.enabled }, set: download.setEnabled)) {
                        Text("Use Compact Ultra")
                            .foregroundStyle(HexTheme.textBase)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { download.setEnabled(!download.enabled) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .tint(HexTheme.success)
                    .disabled(!download.enabled && requirement != nil)
                    .accessibilityIdentifier("compact.enable")
                    SettingsDivider()
                }
                VStack(alignment: .leading, spacing: 10) {
                    TimelineView(.periodic(from: .now, by: 2)) { _ in
                        controls
                    }
                    if let message = download.message { detail(Text(verbatim: message)) }
                    if download.hasFiles, download.progress == nil {
                        Button("Remove encoder", role: .destructive) { confirmRemoval = true }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("compact.remove")
                            .confirmationDialog("Remove Compact Ultra?", isPresented: $confirmRemoval) {
                                Button("Remove encoder", role: .destructive) { download.remove() }
                            } message: {
                                Text("This turns off the experiment and keeps the regular Parakeet Ultra model.")
                            }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            SettingsSectionHeader(title: "How to test")
            note("""
            Allow Full Access, microphone and speech recognition. End any active mic session in \
            ZvuKey, then dictate in another app.
            """)
            note("""
            After you stop, look for Compact Ultra above the keys. Apple Speech means the keyboard \
            used its fallback.
            """)
            if CompactUltraBudget.lean {
                SettingsSectionHeader(title: "Low memory mode")
                note("""
                Swipe typing and basic corrections stay available. Downloaded Russian grammar and \
                punctuation checks pause while Compact Ultra is on. Turn it off to use them again.
                """)
                note("""
                Use Automatic for mixed Russian and English. Choose Russian or English to request \
                a single writing system where the decoder supports it.
                """)
            }
            SettingsSectionHeader(title: "Limits")
            note("""
            No live words. The first result can take several seconds. Check for missed or repeated \
            words, especially when switching languages.
            """)
            note("""
            Apple Speech can take over after 90 seconds, when memory is low or if the Neural Engine \
            is unavailable. The keyboard may restart or ask you to open ZvuKey.
            """)
        }
        .onAppear { download.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { download.refresh() }
        }
    }

    @ViewBuilder private var controls: some View {
        if let progress = download.progress {
            if progress < 1 {
                ProgressView(value: progress) { Text("Downloading encoder") }
            } else {
                ProgressView("Verifying and preparing the encoder")
            }
            Button("Cancel") { download.cancel() }
                .frame(minHeight: 44)
                .accessibilityIdentifier("compact.cancel")
        } else if let requirement {
            detail(Text(verbatim: requirement))
        } else if download.installed {
            if download.enabled {
                if dictation.keyboardSessionEnabled {
                    note("End the active microphone session in ZvuKey to test the keyboard.")
                } else {
                    note("The keyboard will try Compact Ultra after you stop speaking, even where regular Ultra fits.")
                }
                if let limit = KeyboardParakeetSettings().keyboardLimit, limit > 0 {
                    Text("Keyboard memory limit of \(limit / 1_048_576) MiB")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(HexTheme.textMuted)
                }
            } else {
                note("The encoder is installed. Turn on the switch to try it.")
            }
        } else {
            note("""
            Keep Parakeet Ultra (632 MB). The extra encoder downloads from GitHub. Leave 2 GB free \
            for setup and keep ZvuKey open.
            """)
            Button { download.start(cellular: false) } label: {
                Text("Download on Wi-Fi (605 MB)")
                    .foregroundStyle(HexTheme.textContrast)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(HexTheme.bgContrast)
            .controlSize(.large)
            .accessibilityIdentifier("compact.download")
            Button("Use mobile data") { download.start(cellular: true) }
                .frame(minHeight: 44)
                .accessibilityIdentifier("compact.cellular")
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        detail(Text(text))
    }

    private func detail(_ text: Text) -> some View {
        text
            .font(.subheadline)
            .foregroundStyle(HexTheme.textBase)
            .fixedSize(horizontal: false, vertical: true)
    }
}


extension DictationController {
    /// Seed the private App Group once. A deliberate repair reapplies the preset.
    static func applyPersonalDefaults(force: Bool = false, store: UserDefaults? = KeyboardBridge.sharedDefaults) {
        guard let store else { return }
        if CompactUltraModel.devOnly {
            let languages = LanguageSettings(defaults: store)
            languages.setEnglishOnly(false)
            languages.gigaAMModel = .developer
            KeyboardParakeetSettings(defaults: store).isEnabled = false
            MultilingualParakeetSettings(defaults: store).isEnabled = false
            CompactUltraSettings(defaults: store).isEnabled = false
        }
        let key = CompactUltraModel.devOnly ? "copeyKey.dev.v1" : "copeyKey.profile.v1"
        guard force || !store.bool(forKey: key) else { return }
        let languages = LanguageSettings(defaults: store)
        if !CompactUltraModel.devOnly { languages.gigaAMModel = nil }
        languages.dictationLanguage = nil
        languages.keyboardLanguages = [.english, .russian]
        languages.dictationFollowsKeyboard = true
        languages.clearKeyboardNeedsHex()
        FullKeyboardSettings(defaults: store).isEnabled = true
        FullKeyboardSettings(defaults: store).swipeTyping = true
        TwoLanguageDictationSettings(defaults: store).isEnabled = false
        CohereNanoSettings(defaults: store).isEnabled = false
        DictationTranslationSettings(defaults: store).isEnabled = false
        LiveDictationSettings(defaults: store).showsPreview = false
        LiveDictationSettings(defaults: store).typesIntoField = false
        if !CompactUltraModel.devOnly {
            KeyboardParakeetSettings(defaults: store).isEnabled = true
            MultilingualParakeetSettings(defaults: store).isEnabled = true
            CompactUltraSettings(defaults: store).isEnabled = true
        }
        store.set(true, forKey: key)
    }

    func repairPersonalUltra() {
        guard CompactUltraModel.personal else { return }
        Self.applyPersonalDefaults(force: true)
        if CompactUltraModel.devOnly {
            GigaAMDownloads.shared.prepareCopeyDev(repair: true)
            return
        }
        KeyboardParakeetKillGuard.forget()
        let keyboard = KeyboardParakeetSettings()
        keyboard.purgesCompiled = true
        keyboard.setKeyboardState(nil)
        CompactUltraDownload.shared.start(cellular: false, repair: true)
    }
}

/// The app only manages keyboard assets and permissions. No microphone session
/// or speech recognizer runs here, including when a legacy handoff URL arrives.
struct CopeyKeySetup: View {
    @State private var monitor = KeyboardSetupMonitor()
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var oldEncoder = false
    @State private var removalFailed = false
    @State private var readings: [String] = []
    private var compact: CompactUltraDownload { .shared }
    private let dev = GigaAMDownloads.shared

    private var legacy: URL { SpeechModelStore.parakeetUltra.appendingPathComponent("Encoder.mlmodelc") }
    private var shared: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup) != nil
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Keyboard dictation") {
                    if shared && CompactUltraModel.devOnly {
                        Text("GigaAM Dev · Q8 · CPU").font(.headline)
                        Text("English and Russian · Adaptive 5–8 second windows · longer recordings split automatically.")
                        if dev.downloading != nil {
                            ProgressView(value: dev.progress)
                            Text(dev.progress >= 1 ? "Verifying GigaAM Dev…" : "Downloading 255 MB over Wi-Fi…")
                        } else if let message = dev.errorMessage {
                            Text(verbatim: message)
                        } else if dev.keyboardDevEnabled {
                            Label("Ready for the keyboard", systemImage: "checkmark.circle")
                        }
                        Button("Repair GigaAM Dev") { dev.prepareCopeyDev(repair: true) }
                            .disabled(dev.downloading != nil)
                    } else if shared {
                        PersonalUltraCard()
                    } else {
                        Text("Shared storage unavailable. Check the App Group on both targets in Xcode.")
                    }
                }
                Section("Access") {
                    if monitor.microphone == .granted {
                        Label("Microphone allowed", systemImage: "checkmark.circle")
                    } else if monitor.microphone == .undetermined {
                        Button("Allow microphone") { monitor.requestMicrophone() }
                    } else {
                        Text("Allow microphone access in Settings.")
                    }
                    if monitor.keyboardReady {
                        Label("Full Access confirmed", systemImage: "checkmark.circle")
                    } else {
                        Text("Add CopeyKey Keyboard and turn on Allow Full Access. Switch to it in Notes to confirm.")
                    }
                    Button("Open iPhone Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
                Section("Keyboard") {
                    NavigationLink("Languages") { KeyboardLanguagesPage() }
                    NavigationLink("Learned corrections") { CopeyCorrectionsPage() }
                    NavigationLink("Typing and swipe") { KeyboardSettingsPage(fullAccessOn: monitor.fullAccessOn) }
                    Text("Swipe the space bar to switch English and Russian. Tap the microphone in the keyboard to dictate.")
                }
                #if DEBUG
                if !readings.isEmpty {
                    Section("Keyboard memory · MiB · newest first") {
                        ForEach(readings.indices.reversed(), id: \.self) { i in
                            Text(verbatim: readings[i]).font(.caption.monospacedDigit())
                        }
                    }
                }
                #endif
                if !CompactUltraModel.devOnly && oldEncoder && compact.installed && compact.progress == nil {
                    Section("Storage") {
                        Button("Remove unused standard encoder", role: .destructive) {
                            do {
                                try FileManager.default.removeItem(at: legacy)
                                SpeechModelStore.clearComplete(SpeechModelStore.parakeetUltra)
                                oldEncoder = false
                            } catch { removalFailed = true }
                        }
                        Text("Keeps Compact Ultra and all your keyboard settings.")
                        if removalFailed { Text("Could not remove the old encoder. Try again.") }
                    }
                }
            }
            .navigationTitle("CopeyKey")
            .onChange(of: phase, initial: true) { _, value in
                guard value == .active, shared else { return }
                monitor.refresh()
                readings = KeyboardBridge.sharedDefaults?.stringArray(forKey: CompactUltraBudget.memoryHistoryKey) ?? []
                if CompactUltraModel.devOnly {
                    dev.prepareCopeyDev()
                    return
                }
                oldEncoder = FileManager.default.fileExists(atPath: legacy.path)
                compact.refresh()
                if compact.installed {
                    compact.setEnabled(true)
                } else if compact.message == nil {
                    compact.start(cellular: false)
                }
            }
        }
    }
}

struct PersonalUltraCard: View {
    private let compact = CompactUltraDownload.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Compact Ultra").font(.headline)
            if let progress = compact.progress {
                ProgressView(value: progress)
                Text(progress >= 1 ? "Verifying and preparing the encoder…" : "Preparing keyboard files on Wi-Fi…")
            } else if let message = compact.message {
                Text(verbatim: message)
            } else if compact.installed && compact.enabled {
                Label("Ready for the keyboard", systemImage: "checkmark.circle")
            } else {
                Text("Connect to Wi-Fi. A fresh setup downloads about 642 MB.")
            }
            Button("Repair Compact Ultra") {
                DictationController.shared.repairPersonalUltra()
            }
            .disabled(compact.progress != nil)
            Text("Repair restores English and Russian and resets failed keyboard loads. Switch keyboards and back to retry.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct CopeyCorrectionsPage: View {
    @State private var enabled = TypingJournalSettings().isEnabled
    @State private var bias = TypingJournalSettings().biasEnabled
    @State private var disabled = TypingJournalSettings().disabledDictationFixes
    @State private var snapshot = TypingJournalSnapshot()
    @State private var failed = false

    var body: some View {
        List {
            Section {
                Toggle("Learn how I type", isOn: $enabled)
                    .onChange(of: enabled) { _, value in TypingJournalSettings().isEnabled = value }
                if !CompactUltraModel.devOnly {
                    Toggle("Favor learned spellings in speech", isOn: $bias)
                        .disabled(!enabled)
                        .onChange(of: bias) { _, value in TypingJournalSettings().biasEnabled = value }
                }
            } footer: {
                Text("Correct a dictated word twice the same way within a minute of each dictation. CopeyKey remembers consistent fixes on this device.")
            }
            ForEach(["en", "ru"], id: \.self) { code in
                Section(code == "ru" ? "Russian" : "English") {
                    let fixes = snapshot.personalFixes(code)
                    if fixes.isEmpty { Text("No confirmed corrections yet").foregroundStyle(.secondary) }
                    ForEach(fixes) { fix in
                        Toggle(isOn: applied(fix, code)) {
                            VStack(alignment: .leading) {
                                Text(verbatim: "\(fix.heard) → \(fix.meant)")
                                Text("Corrected \(fix.count) times").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Forget", role: .destructive) {
                                if TypingJournal.forgetPersonalFix(fix, language: code) { reload() }
                                else { failed = true }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Learned corrections")
        .onAppear { reload() }
        .alert("Couldn’t remove the correction", isPresented: $failed) { Button("OK") {} }
    }

    private func applied(_ fix: DictationLearnedFix, _ code: String) -> Binding<Bool> {
        let key = code + ":" + fix.id
        return Binding(get: { !disabled.contains(key) && !disabled.contains(fix.id) }, set: { value in
            if disabled.remove(fix.id) != nil {
                disabled.insert((code == "ru" ? "en:" : "ru:") + fix.id)
            }
            if value { disabled.remove(key) } else { disabled.insert(key) }
            TypingJournalSettings().disabledDictationFixes = disabled
        })
    }

    private func reload() {
        snapshot = TypingJournal.load(from: FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
            .appendingPathComponent(TypingJournal.fileName))
        disabled = TypingJournalSettings().disabledDictationFixes
    }
}
