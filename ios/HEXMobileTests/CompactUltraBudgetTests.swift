@testable import HEX
import XCTest

final class CompactUltraBudgetTests: XCTestCase {
    @MainActor func testPersonalPresetIsIdempotentAndRepairRestoresLayoutFollowing() throws {
        let suite = "CopeyKey-" + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let languages = LanguageSettings(defaults: store)
        languages.setEnglishOnly(true)
        DictationController.applyPersonalDefaults(store: store)
        XCTAssertFalse(languages.englishOnly)
        XCTAssertEqual(languages.keyboardLanguages, [.english, .russian])
        XCTAssertTrue(languages.dictationFollowsKeyboard)
        XCTAssertTrue(CompactUltraSettings(defaults: store).isEnabled)
        XCTAssertTrue(MultilingualParakeetSettings(defaults: store).isEnabled)
        XCTAssertTrue(KeyboardParakeetSettings(defaults: store).isEnabled)
        XCTAssertFalse(LiveDictationSettings(defaults: store).wantsLiveWords)
        languages.dictationFollowsKeyboard = false
        DictationController.applyPersonalDefaults(store: store)
        XCTAssertFalse(languages.dictationFollowsKeyboard)
        DictationController.applyPersonalDefaults(force: true, store: store)
        XCTAssertTrue(languages.dictationFollowsKeyboard)
    }

    func testCompactScriptFollowsTheSpaceBarOnlyWhenEnabled() throws {
        let suite = "CompactLanguage-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = LanguageSettings(defaults: defaults)
        func hint() -> String? { CompactUltraBudget.hint(settings.compactDictationPreference) }
        settings.keyboardLanguages = [.english, .russian]
        settings.currentKeyboardLanguage = .russian
        settings.automaticDictationLanguage = "en-US"
        XCTAssertNil(hint())
        settings.dictationFollowsKeyboard = true
        XCTAssertEqual(hint(), "ru")
        settings.currentKeyboardLanguage = .english
        XCTAssertEqual(hint(), "en")
        settings.dictationLanguage = "ru-RU"
        XCTAssertEqual(hint(), "ru")
        settings.dictationLanguage = "et-EE"
        XCTAssertNil(hint())
        settings.dictationLanguage = nil
        settings.keyboardLanguages = [.russianPhonetic, .spanish]
        XCTAssertEqual(hint(), "ru") // stale English selection resolves to the first layout
        settings.currentKeyboardLanguage = .spanish
        XCTAssertNil(hint())
        settings.keyboardLanguages = [.english]
        XCTAssertNil(hint())
        settings.keyboardLanguages = [.english, .russian]
        settings.dictationFollowsKeyboard = false
        XCTAssertNil(hint())
    }

    func testCompactResultHasItsOwnKeyboardBadge() throws {
        let result = try XCTUnwrap(DictationRecognizer(rawValue: "compactUltra"))
        XCTAssertEqual(result.name, "Compact Ultra")
        XCTAssertNotEqual(result, DictationEngine.parakeetUltra.recognizer)
    }

    @MainActor func testSettingsOnlyOverridesTheSmallKeyboardMessageForAnActiveTrial() throws {
        let date = Date(timeIntervalSince1970: 1000)
        let limit = 77 * KeyboardParakeetBudget.megabyte
        func line(
            _ compact: Bool, _ state: KeyboardParakeetSettings.KeyboardState? = nil,
            reason: KeyboardParakeetSettings.UnavailableReason? = nil
        ) -> String? {
            KeyboardParakeetStatus.multilingualLine(
                isDownloaded: true, takesLanguage: true, fitsKeyboard: false, compact: compact,
                keyboardState: state.map { ($0, date) }, reason: reason, keyboardLimit: limit, now: date
            )
        }
        XCTAssertEqual(line(false), KeyboardParakeetStatus.tooSmallLine(keyboardLimit: limit))
        XCTAssertTrue(try XCTUnwrap(line(true)).contains("Compact Ultra"))
        XCTAssertTrue(try XCTUnwrap(line(true, .preparing)).contains("Compact Ultra"))
        XCTAssertNotEqual(line(true, .unavailable, reason: .shortOfMemory), line(false))
        XCTAssertEqual(
            line(true, .unavailable, reason: .loadFailed), KeyboardParakeetStatus.unavailableLine(.loadFailed)
        )
    }

    func testCompactProjectContainsTheNoticeInBothProductsAndNoWeights() throws {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let keyboard = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("HEXKeyboard.appex")))
        let expected = ProcessInfo.processInfo.environment["ZVUKEY_EXPECT_COMPACT"].map { $0 == "1" }
            ?? CompactUltraModel.included
        for bundle in [Bundle.main, keyboard] {
            XCTAssertEqual(bundle.url(forResource: "CompactUltra-v1", withExtension: "txt") != nil, expected)
            XCTAssertNil(bundle.url(forResource: "Folded", withExtension: "mlmodelc"))
        }
    }

    func testCompactEligibilityDoesNotChangeNormalSelection() {
        let small = KeyboardParakeetPlan.multilingual(
            language: "ru-RU", downloaded: true, fitsKeyboardLimit: false
        )
        XCTAssertNil(small.modelChoice)
        XCTAssertEqual(small.compactUltraLanguage, "ru-RU")
        let excluded: [KeyboardParakeetPlan] = [
            .off, .twoLanguage, .tooSmall, .readyV2(language: "en-US"),
            .awaitingV2DownloadUsingUltra(language: "en-US"),
            .multilingual(language: "ru-RU", downloaded: false, fitsKeyboardLimit: true)
        ]
        for plan in excluded { XCTAssertNil(plan.compactUltraLanguage) }
    }

    func testPersonalResidencyProtectsNextCapture() {
        let mib = KeyboardParakeetBudget.megabyte
        XCTAssertFalse(CompactUltraBudget.canRetain(32 * mib - 1, personal: true))
        XCTAssertTrue(CompactUltraBudget.canRetain(32 * mib, captureCost: 20 * mib, personal: true))
        XCTAssertFalse(CompactUltraBudget.canRetain(32 * mib, captureCost: 20 * mib + 1, personal: true))
        XCTAssertTrue(CompactUltraBudget.canRetain(35 * mib, personal: true))
        XCTAssertFalse(CompactUltraBudget.canRetain(35 * mib))
        XCTAssertFalse(CompactUltraBudget.canRetain(45 * mib, recentPressure: true, personal: true))
        XCTAssertFalse(CompactUltraBudget.canRetain(45 * mib, extraModels: true, personal: true))
    }

    func testLiveBudgetAndWindowEdges() {
        let mib = KeyboardParakeetBudget.megabyte
        XCTAssertFalse(CompactUltraBudget.canLoad(0))
        XCTAssertFalse(CompactUltraBudget.canLoad(48 * mib - 1))
        XCTAssertTrue(CompactUltraBudget.canLoad(48 * mib))
        let observed = 49_477_528
        XCTAssertFalse(CompactUltraBudget.canLoad(observed))
        func retry(_ free: Int, rise: Int? = nil) -> Bool {
            CompactUltraBudget.mayRetry(previousPeakRise: rise, pressure: false, purging: false, free: free)
        }
        XCTAssertTrue(retry(observed))
        XCTAssertTrue(retry(44 * mib)) // 44.61 MiB after cleanup on the phone
        XCTAssertTrue(retry(40 * mib))
        XCTAssertFalse(retry(40 * mib - 1))
        XCTAssertFalse(retry(32 * mib - 1, rise: mib))
        XCTAssertTrue(retry(32 * mib, rise: 20 * mib))
        XCTAssertFalse(retry(32 * mib, rise: 20 * mib + 1))
        XCTAssertFalse(retry(44 * mib, rise: 0))
        XCTAssertTrue(CompactUltraBudget.mayRetry(previousPeakRise: 30 * mib, pressure: false, purging: false, free: observed))
        XCTAssertFalse(CompactUltraBudget.mayRetry(previousPeakRise: nil, pressure: true, purging: false, free: observed))
        XCTAssertFalse(CompactUltraBudget.mayRetry(previousPeakRise: 36 * mib, pressure: false, purging: false, free: observed))
        XCTAssertFalse(CompactUltraBudget.mayRetry(previousPeakRise: 30 * mib, pressure: true, purging: false, free: observed))
        XCTAssertFalse(CompactUltraBudget.mayRetry(previousPeakRise: 30 * mib, pressure: false, purging: true, free: observed))
        XCTAssertFalse(CompactUltraBudget.canRetain(40 * mib - 1))
        XCTAssertTrue(CompactUltraBudget.canRetain(40 * mib))
        XCTAssertFalse(CompactUltraBudget.needsWindows(4.8))
        XCTAssertTrue(CompactUltraBudget.needsWindows(4.8 + 1.0 / 16000))
        XCTAssertFalse(CompactUltraBudget.accepts(.nan))
        XCTAssertFalse(CompactUltraBudget.accepts(0))
        XCTAssertTrue(CompactUltraBudget.accepts(90))
        XCTAssertFalse(CompactUltraBudget.accepts(90 + 1.0 / 16000))
    }

    func testLeanModeUsesTheMeasuredLimitFirst() {
        let gib: UInt64 = 1 << 30
        let mib = KeyboardParakeetBudget.megabyte
        XCTAssertTrue(CompactUltraBudget.constrained(limit: 77 * mib, physical: 8 * gib))
        XCTAssertFalse(CompactUltraBudget.constrained(limit: 131 * mib, physical: 6 * gib))
        XCTAssertTrue(CompactUltraBudget.constrained(limit: nil, physical: 6 * gib))
        XCTAssertFalse(CompactUltraBudget.constrained(limit: nil, physical: 8 * gib))
    }

    func testLeaveSpaceForObservedCaptureAndCompetingWork() {
        let mib = KeyboardParakeetBudget.megabyte
        XCTAssertTrue(CompactUltraBudget.canRetain(42 * mib, captureCost: 30 * mib))
        XCTAssertFalse(CompactUltraBudget.canRetain(42 * mib, captureCost: 31 * mib))
        XCTAssertFalse(CompactUltraBudget.canRetain(50 * mib, recentPressure: true))
        XCTAssertFalse(CompactUltraBudget.canRetain(50 * mib, extraModels: true))
    }

    func testAutomaticPreservesBothScripts() {
        XCTAssertNil(CompactUltraBudget.hint(nil))
        XCTAssertNil(CompactUltraBudget.hint("et-EE"))
        XCTAssertEqual(CompactUltraBudget.hint("ru-RU"), "ru")
        XCTAssertEqual(CompactUltraBudget.hint("en_US"), "en")
        XCTAssertEqual(CompactUltraBudget.script("Встреча в 15"), "cyrillic")
        XCTAssertEqual(CompactUltraBudget.script("Отправь pull request"), "mixed")
        XCTAssertEqual(CompactUltraBudget.script("Hello!"), "latin")
        XCTAssertEqual(CompactUltraBudget.script("123"), "other")
    }
}
