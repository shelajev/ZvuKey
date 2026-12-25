# Lean dictation branch

This personal build uses the existing Compact Ultra installer. It keeps both keyboard layouts, swipe typing, the ordinary speech models and the Apple fallback. The memory changes run automatically with Compact Ultra enabled on keyboards reporting a limit below 131 MiB. Before a measurement, the fallback is less than 7 GiB physical RAM. No permissions or downloaded files are changed.

## Try it on a Mac

Use Xcode 26+, XcodeGen 2.46+, uv and Python 3.12 or newer. The signing team needs App Groups. Use your own unique bundle prefix so the test app can coexist with TestFlight. From the repository root, replace the two signing placeholders.

```sh
cd ios
mkdir -p build
git clone --depth 1 --branch v0.18.5 https://github.com/FluidInference/FluidAudio.git build/FluidAudio-0.18.5
python3 benchmark/compact-ultra/prepare.py --fluid build/FluidAudio-0.18.5
python3 benchmark/compact-ultra/prepare.py --check
python3 scripts/personal-project.py --compact-ultra --team YOURTEAMID --bundle-id net.yourdomain.zvulean
open HEXMobile.xcodeproj
```

Select the **HEXMobile** scheme and the connected phone, then Run. Keep using the same project. After a source update that changes the project, repeat generation with the saved profile using `python3 scripts/personal-project.py --compact-ultra`. See [Signing](../Signing/README.md) for the team requirements. A standalone keyboard without an App Group cannot use these models.

Enable this keyboard and Full Access. Grant microphone and speech permissions. Choose Standard speech models and Multilingual Parakeet Ultra. Keep the regular download installed. Turn off English only, two-language dictation, remote dictation, Cohere and translation. Install the extra encoder in Dictation → Compact Ultra and enable it. Leave 2 GB free for installation. End the host app's mic session. In Notes, look for Compact Ultra beside Undo after stopping.

## What to compare

1. Say “Сегодня хорошая погода” with Dictation set to Automatic and Keyboard → Languages → English and Russian → Switch dictation too enabled. Swipe the space bar to Russian first. Switch to English and say “The build failed yesterday”. Repeat without closing Notes. The debug probe should show joint support for the script filter and requested script ru then en. Explicit dictation choices take priority until the next layout switch clears them. For unrestricted mixed speech, turn the switch off and choose Automatic. Compare “Проверь GitHub Actions после последнего pull request”. FluidAudio prefers matching writing systems among available decoder candidates. This may suppress English terms in Russian mode and cannot distinguish English from other Latin-script languages.
2. Repeat a 10–30 second phrase across several windows. Compare with Compact off and record the actual badge. Apple Speech is a fallback. With locally enabled typing diagnostics in a debug build, the new script comparison records the raw and final writing systems and translation status. Existing typing logs can contain personal text. Only use synthetic test phrases and keep logs private.
3. Try 20 turns with swipe between turns and a Russian pack installed. Measure free memory before and after reclaim, capture peak, first and repeated stop-to-text latency, fallback and restart counts. Also switch apps during recovery and check that no recording starts.
4. Turn Compact off to restore pack inference. Regenerate without the compact flag for the ordinary project.

## Resource policy

- A memory-blocked route tries to reclaim idle resources before the final recheck. The keyboard waits for queued typing-model cleanup, releases an idle Compact manager and samples again after a short settle. It never schedules a recording on its own. Repeated polls cannot continuously purge caches.
- In the constrained keyboard, downloaded Russian grammar and punctuation inference pause while Compact is enabled. Built-in rules stay available. The next compact decode waits for earlier synchronous checks to finish. The main app keeps its normal behavior.
- Retention needs at least 40 MiB free, the observed capture cost plus 12 MiB reserve, no recent pressure and no enabled English spelling review competing for the typing decoder. Files sitting on disk alone do not force a reload.
- The recording view already uses UIKit. The keyboard requests 10 Hz instead of 30 Hz in low memory mode. Advanced formatting, review, live words and vocabulary remain accessible in one expandable group.

The branch keeps the released 8-bit encoder. In a Linux simulation of the exported graphs with a reference frontend and greedy decoder, 25 complete public FLEURS test clips up to 4.8 s yielded 13 word edits for 8-bit and 15 for mixed 4/6-bit over 277 words. Only five clips were Russian. The weight files were 604,712,064 and 346,725,504 bytes. These figures do not measure iPhone RAM, latency or bilingual accuracy. No weights or recordings are checked in.
