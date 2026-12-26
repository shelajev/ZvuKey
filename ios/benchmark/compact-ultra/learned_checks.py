"""Emit a synthetic Swift executable source from staged code for swiftc -parse-as-library."""
from pathlib import Path
here = Path(__file__).resolve().parent
ios = here.parents[1]
shared = ios / "HEXShared"
print("import Foundation")
for name in ("DictationEditInference", "DictationEditTracker"):
    print((shared / (name + ".swift")).read_text())
fixes = (shared / "DictationCorrections.swift").read_text()
print(fixes[:fixes.index("nonisolated enum DictationCorrections")])
print(fixes[fixes.index("nonisolated struct DictationLearnedFix"):])
learning = (shared / "FullKeyboard/TypingJournalLearning.swift").read_text()
print(learning.split("nonisolated struct TypingJournalDictationOutcome")[0])
print("nonisolated struct TypingJournalSnapshot { static let dictationFixLimit = 1000; var dictationFixes: [TypingJournalDictationFix] }")
print(learning[learning.index("extension TypingJournalSnapshot {"):learning.index("    /// Word fixes counted")] + "}")
layout = (shared / "FullKeyboard/KeyboardLayout.swift").read_text()
print(layout[layout.index("nonisolated enum CopeyHeight"):])
decoder = (ios / "build/compact-ultra/FluidAudio/Sources/FluidAudio/ASR/Parakeet/SlidingWindow/TDT/Decoder/TdtDecoderV3.swift").read_text()
print(decoder[decoder.index("public struct CopeyWordBias"):decoder.index("internal struct TdtDecoderV3:")])
print((here / "LearnedChecks.swift").read_text())
