# CopeyKey · personal iPhone build

CopeyKey keeps swipe typing and defaults to English and Russian. Switch languages by swiping the space bar. GigaAM Dev Q8_0 is the only keyboard recognizer. It reads windows of up to 8 seconds, or 5 when memory is short, and keeps the verified model mapped for up to 30 seconds between dictations. Audio is not kept with it. The project still links the previous Compact dependencies for comparison builds. The app handles installation, repair and keyboard settings only. Apple Speech fallback, live Apple transcription, Apple Intelligence cleanup and remote dictation are disabled in this profile.

## Try it on a Mac

Use Xcode 26+, XcodeGen 2.46+, uv and Python 3.12 or newer. The signing team needs App Groups. Use your own unique bundle prefix so the test app can coexist with TestFlight. Use a fresh checkout of `lean-dictation`. Replace the team and bundle prefix below. The prefix also determines the App Group and handoff URL scheme. Never reuse the installed ZvuKey prefix.

```sh
cd ios
mkdir -p build
git clone --depth 1 --branch v0.18.5 https://github.com/FluidInference/FluidAudio.git build/FluidAudio-0.18.5
python3 benchmark/compact-ultra/prepare.py --fluid build/FluidAudio-0.18.5
python3 benchmark/compact-ultra/prepare.py --check
python3 scripts/personal-project.py --compact-ultra --team YOURTEAMID --bundle-id net.yourdomain.copeykey
open HEXMobile.xcodeproj
```

Select **HEXMobile** and the phone, then Run. The installed names are **CopeyKey** and **CopeyKey Keyboard**. Some inherited copy still says ZvuKey. After the first generation, `python3 scripts/personal-project.py` remembers the Compact project and signing choices. Restage after changes to the generator or FluidAudio patch.

Open CopeyKey on Wi-Fi. The app downloads 255,076,352 bytes automatically, verifies SHA-256 and stores one shared GGUF file. Existing Ultra files stay on disk and are ignored. Wait for **Ready for the keyboard**. On a fresh install allow the microphone, add CopeyKey Keyboard and enable Full Access. **Repair GigaAM Dev** verifies the file, replaces a corrupt copy and resets interrupted loads. Switch keyboards and back after repair.

## GigaAM Dev phone checks

1. Dictate a short phrase in Russian and another in English. Look for **GigaAM Dev** after each insertion. Layout affects formatting. Dev detects speech without a language hint.
2. Dictate continuously for 15–30 seconds, in a quiet room and with background noise. Check words near splits. Windows are up to 8 seconds with 50 MiB free and no memory warning in the last minute, otherwise 5. Headroom is checked again before each inference. Once it falls, the rest of that recording uses 5-second windows. A failed window over 5 seconds is reread in shorter pieces. Splits prefer a pause measured against background noise, then the quietest 120 ms. `[…]` marks audio that could not be recognized.
3. Dictate twice within 30 seconds. The second turn should show **verified cache** and **reuse**. The first turn in each keyboard process hashes the whole file. Later turns skip that while the file's identity is unchanged. The model stays mapped for 30 seconds only while a keyboard is on screen, with 44 MiB free and no recent warning.
4. Switch apps, swipe and repeat. In debug readings, compare each window's length, cap and cut, inference time and free memory, then **Dev total** with **retained** or the release reason. The trial requires 40 MiB free before capture, 36 before loading and 24 before each decode. These are admission checks, not measured peaks. The simulator cannot validate them.
5. If iOS ends the keyboard during a recording, the next keyboard process stays at 5 seconds. A second interruption in a row sets the model aside for a day or until repair.
6. Before setup finishes, check the keyboard offers setup guidance without starting another recognizer.

## Previous Compact Ultra build

The remaining notes describe the earlier build at `a38e89c`. Use that revision to reproduce the Ultra comparison.

Open CopeyKey on Wi-Fi. Allow the microphone, add CopeyKey Keyboard and enable Full Access. Leave about 3 GB free during installation. A clean install transfers **642,238,370 bytes** of model assets. The folded encoder ZIP is 605,290,144 bytes. The remaining 36,948,226 bytes comprise the preprocessor, decoder, joint network and vocabulary from FluidInference/parakeet-ultra-coreml at revision `95eaa59a39d4394f047a4dc5cce480388a60d1b6`. The app verifies each file and publishes a separate completion marker. Standard Ultra and English V2 are unnecessary.

Upgrade in place to reuse a verified Compact encoder and matching support files. After setup, **Remove unused standard encoder** appears if the old encoder is still present. **Repair Compact Ultra** reapplies the preset, clears failed-load flags and rechecks the support files. Switch keyboards and back before dictating again. A failed recording is not guaranteed to be recoverable.

## Phone checks

1. In Notes say “Сегодня хорошая погода” on Russian, then “The build failed yesterday” on English. Check the Compact Ultra badge and debug probe for ru then en. The preference filters script candidates and may suppress mixed speech.
2. Repeat a 10–30 second phrase. Try 20 turns with swipe between turns and a Russian pack installed. Compare peak memory, latency and keyboard restarts.
3. Before setup finishes, try the keyboard. It should show instructions before capture. Verify a failed decode never runs Apple Speech. Check that the original ZvuKey keyboard still works independently.

## Personal keyboard

CopeyKey skips Quick Fix and post-dictation review, including when older preferences are enabled. Swipe, word suggestions and text replacements stay available. On large portrait phones the mic and suggestions move up 7 pt inside the extension. The mic retains a 44 pt touch target. The host may add a separate band above this area.

Opening the keyboard skips Apple Speech language discovery and queries translation languages only when translation is enabled. English and Russian initialize the system checker on demand. Before Compact capture the keyboard drops its checker instances and word-validity caches.

For a debug comparison, open a fresh keyboard, swipe, dictate twice, then inspect Keyboard memory in the setup app. Compare Before keys, Keys visible and Lexicon ready to Capture and Released or Retained. Each sample covers the entire extension process. Overlapping work and system caches can affect the differences.

Debug readings include a process ID and the number of live, weakly tracked input views in that process. Hidden views can be alive without a mounted keyboard. Compare readings across app switches before attributing memory growth to overlapping views.

## Resource policy

- Below 48 MiB free, the personal keyboard trims after capture and rechecks. With no recent pressure or pending recompilation, the first retry needs 40 MiB free. After a successful sampled load in that process, the retry needs the larger of 32 MiB and the largest measured rise plus 12 MiB. The duration-dependent decode check still applies. Debug sampling can miss brief peaks.

- A memory-blocked route tries to reclaim idle resources before the final recheck. The keyboard waits for queued typing-model cleanup, releases an idle Compact manager and samples again after a short settle. It never schedules a recording on its own. Repeated polls cannot continuously purge caches.
- In the constrained keyboard, downloaded Russian grammar and punctuation inference pause while Compact is enabled. Built-in rules stay available. The next compact decode waits for earlier synchronous checks to finish. The main app keeps its normal behavior.
- After a successful decode, CopeyKey keeps the reset manager with at least 32 MiB free and room for the last measured capture cost plus 12 MiB. The full profile keeps its 40 MiB floor. Recent pressure or a pending cache purge prevents personal retention. Below 18 MiB free during capture the keyboard sheds the manager. iOS can always end the extension.
- In debug readings, Retained means the manager stayed loaded at the end of a turn. Reused confirms a successful decode without reloading. Compare Load + decode and Reused milliseconds for similar length clips. Timing starts after capture and prior cleanup, and excludes text insertion. The mic figure is the largest sampled drop in free memory during capture.
- The recording view already uses UIKit. The keyboard requests 10 Hz instead of 30 Hz in low memory mode. The setup screen keeps language and typing settings available.

The branch keeps the released 8-bit encoder. In a Linux simulation of the exported graphs with a reference frontend and greedy decoder, 25 complete public FLEURS test clips up to 4.8 s yielded 13 word edits for 8-bit and 15 for mixed 4/6-bit over 277 words. Only five clips were Russian. The weight files were 604,712,064 and 346,725,504 bytes. These figures do not measure iPhone RAM, latency or bilingual accuracy. No weights or recordings are checked in.

## Learned corrections and keyboard height

The personal build uses the patched local FluidAudio package and defines COPEY_LEARNED on the keyboard. For an existing checkout, move the old generated build/compact-ultra folder aside before staging the three patches and regenerating the compact project. The installed model assets have not changed.

In CopeyKey open **Learned corrections**. The typing journal and speech bias default to on. The list has no seed words. In a normal autocorrect-enabled field, dictate a sentence, correct a misheard name with the keyboard within 60 seconds and finish the edit by leaving the field. Repeat in the same language. Only consistent substitutions confirmed twice qualify. The list uses language-tagged records already on the phone and ignores older untagged pairs. Protected fields and Incognito skip the new hints. Switch off a pair to suppress it, or swipe the row to forget it. Turning off the speech switch still permits post-transcription corrections. Turning off learning also disables use of learned dictation corrections.

The decoder gets up to 32 high-frequency single-word pairs from the current language per recording. It only reranks close nonblank alternatives in the joint network's top 64. At a word start both full spellings must match. A continuation needs a matching prefix of at least two characters and a competing continuation unique to the correction. The logit margin is 0.40, rising to 0.65 after four observations. These are experimental cutoffs. The original word-boundary replacements still cover phrases and capitalization. Check real names and unrelated similar words before drawing accuracy conclusions.

In Telegram compare a blank field with and without the Paste chip. Debug Layout readings give the input view's top coordinate in its window, view height, window height and applied correction in points. On a large portrait phone the keyboard subtracts 17 points from its requested height only when a matching inset is visible in the keyboard window at appearance. Host-owned space outside that window cannot be measured this way.

### Synthetic checks

After staging, in an authorized Swift 6 environment, run from ios in a temporary build directory.

```sh
checks=$(mktemp -d)
python3 benchmark/compact-ultra/learned_checks.py > "$checks/Checks.swift"
swiftc -swift-version 6 -parse-as-library "$checks/Checks.swift" -o "$checks/check"
"$checks/check"
```

The check compiles the edit tracker, learning and decoder decision code with synthetic terms, a minimal in-memory journal snapshot and synthetic geometry. It does not run Core ML or UIKit.
