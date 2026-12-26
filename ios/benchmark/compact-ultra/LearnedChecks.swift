// Synthetic, no audio or access to the user's learning store.
@main
struct LearnedChecks {
    @MainActor static func main() async {
        let tracker = DictationEditTracker()
        var records = [TypingJournalDictationFix]()
        var code = "en"
        tracker.onResult = { result in
            records = TypingJournalDictationFix.merging(result, into: records, at: 1, language: code, separateLanguages: true)
        }
        func exercise(_ heard: String, _ meant: String) {
            tracker.willInsert(heard: heard, inserted: heard, context: .init(before: "", after: "", hasText: false))
            tracker.observe(.init(before: heard, after: "", hasText: true), fromKeys: true)
            tracker.finish(.init(before: meant, after: "", hasText: true))
        }
        func fixes(_ lang: String) -> [DictationLearnedFix] {
            TypingJournalSnapshot(dictationFixes: records).personalFixes(lang)
        }
        exercise("Call Marin today", "Call Martin today")
        precondition(fixes("en").isEmpty)
        exercise("Call Marin today", "Call Martin today")
        precondition(fixes("en").count == 1 && fixes("ru").isEmpty)
        code = "ru"
        exercise("Это Марина здесь", "Это Марьяна здесь")
        exercise("Это Марина здесь", "Это Марьяна здесь")
        precondition(fixes("ru").count == 1)
        func make(_ lang: String) -> CopeyWordBias {
            CopeyWordBias(script: lang, pairs: fixes(lang).map { ($0.heard, $0.meant, $0.count) })
        }
        let en = make("en"), ru = make("ru")
        let tokens = [0:"▁Mar", 1:"in", 2:"tin", 3:"▁Мар", 4:"ина", 5:"ьяна", 6:"▁Marin", 7:"▁Martin", 8:"▁M", 9:"▁T"]
        func pick(_ model: CopeyWordBias, _ old: Int, _ new: Int, _ previous: [Int], _ gap: Float = 0.2) -> Int {
            var id = old, score: Float = 0.8
            model.prefer(label: &id, score: &score, ids: [old,new], logits: [3,3-gap], vocabulary: tokens, previous: previous, blank: 10)
            precondition(score.isFinite)
            return id
        }
        precondition(pick(en, 1, 2, [0]) == 2 && pick(ru, 4, 5, [3]) == 5)
        precondition(pick(ru, 1, 2, [0]) == 1 && pick(en, 4, 5, [3]) == 4)
        precondition(pick(en, 1, 2, [0], 1.5) == 1 && pick(en, 1, 2, []) == 1)
        precondition(pick(en, 6, 7, []) == 7 && pick(en, 10, 7, []) == 10)
        precondition(pick(en, 8, 9, []) == 8 && pick(en, 6, 10, []) == 6)
        let active = await CopeyWordBias.$current.withValue(en) {
            await withTaskGroup(of: Int.self) { group in
                group.addTask { CopeyWordBias.current?.count ?? 0 }
                return await group.next()
            }
        }
        precondition(active == 1 && CopeyWordBias.current == nil)
        code = "en"
        exercise("Call Marin today", "Call Marvin today")
        precondition(fixes("en").isEmpty && fixes("ru").count == 1)
        for (top, width, window, height, expected) in [(17,428,270,253,17), (0,428,253,253,0),
            (17,428,926,253,0), (17,390,270,253,0), (17,428,300,280,0), (34,428,287,253,0)] {
            precondition(CopeyHeight.adjustment(top: CGFloat(top), width: CGFloat(width),
                windowHeight: CGFloat(window), requested: CGFloat(height)) == CGFloat(expected))
        }
        print("PASS: edit tracking, EN/RU separation, conflicting corrections, top-K decisions, task isolation, keyboard heights")
    }
}
