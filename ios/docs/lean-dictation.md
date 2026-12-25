# CopeyKey · personal iPhone build

CopeyKey keeps swipe typing and defaults to English and Russian. Switch languages by swiping the space bar. Compact Ultra is the only keyboard recognizer. The app handles installation, repair and keyboard settings only. Apple Speech fallback, live Apple transcription, Apple Intelligence cleanup and remote dictation are disabled in this profile.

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
