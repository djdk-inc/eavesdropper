# History

Why the code is the way it is. The code has no comments; reasons live here, one section per decision.

## Repo shape (2026-12-07)

- One config home, `pyproject.toml`: version, Swift pin, Info.plist keys, entitlements, input pins, gate budget and comment rules, the directive map and the live-test fixture. Plists and entitlements are generated at build.
- Diarizer code and models are downloaded at build, pinned by sha256, into `~/Library/Caches/Eavesdropper`, which every worktree shares. They had been committed (21 MB of models, 17k lines of FluidAudio: 95% of the repo) so that nothing was fetched at build, but `uv` already fetches every Python tool, and a hash pin gives the same bytes or a failed build. The app itself still never fetches.
- FluidAudio is upstream v0.18.4 (`e0c6103b`) minus its ASR, TTS, VAD, online diarizers and downloader, plus `src/swift/fluidaudio.patch`: models load only from a local folder, `ModelNames` trimmed, `BlasIndex` moved to `Shared/Math`, a stand-in `ProgressHandler`. Updating: change the pin, regenerate the patch.
- Hugging Face files come by plain `resolve/<commit>/<path>` URLs: `huggingface_hub` would have added ten packages to do the same.
- `./build.sh` stays a shim because every djdk-inc Mac app answers to `./build.sh test|install|release`. The pre-push hook stays `.githooks/pre-push` with `core.hooksPath` rather than lefthook, which would mean unsetting a config the settings deny to agents.
- The WhatsApp web guest is TypeScript on Bun and asks Chrome for an OS-assigned DevTools port.

## One Swift build graph, no SwiftPM

`scripts/swift.py`

- SwiftPM can't build inside the Claude Code sandbox: Foundation stages atomic writes in `/var/folders/.../TemporaryItems`, which the sandbox denies. The gate once mirrored `Package.swift` by hand; now `scripts/swift.py` is the only definition, used by the gate (debug) and the app and releases (`-O -wmo`). Independent modules compile at once.

## A 15 s gate from worktree-local caches (2026-12-07)

`scripts/swift.py`, `scripts/gate.py`, `[tool.gate]`

- Debug Swift compiles use batch mode, `-j` and file-hashing incremental builds through an output-file map. Without batch mode the driver ran one frontend per file, each reloading the SDK modules.
- Every debug module's outputs are kept in `.build/debug/store/<fingerprint>`, so a revert or branch switch is a copy, not a compile. Entries unused for 14 days are pruned. Release builds don't use the store: `./build.sh release` builds twice and must compile both times.
- Caches stay inside the worktree. A shared store would make a new worktree's first gate warm too, but a cache shared across sessions is ruled out. The first gate in a worktree builds the clang module cache (~60 s), so while that cache is empty the gate is held to `cold_seconds`, not `full_seconds`.
- Measured on `main` → here: cold 72 → 61 s; no-op 2 s; app edit 6 → 5.5 s; Core edit 8.3 → 8.8 s; revert 8 → 2 s.

## Isolation: a sandboxed recorder and a networked helper

`[tool.eavesdropper.entitlements]`, `src/swift/EavesdropperCalendar`, `src/swift/Eavesdropper/CalendarClient.swift`

- Audio and transcripts must not be able to leave the Mac, so their process has no network entitlement, checked on the built app and at runtime (`--network-selftest`).
- A separate helper fetches the calendar and hands over metadata only, through a file the recorder may read but not write. The recorder asks for a fresh snapshot (up to 30 s), then takes one under a day old, else titles by time.
- Apple Events go only to listed browsers, and only to ones running with active audio, so a query never launches a browser.

## Recordings stay on the wall clock and survive a crash

`CallRecorder.swift`, `Timeline.swift`, `RecordingFiles.swift`

- `.m4a` is unreadable after a hard kill; CAF isn't. Recordings are CAF until transcribed; the `.caf` goes only once the `.m4a` reads back at full length.
- The system-audio tap skips cycles (23 s lost in a 263 s call), so gaps are padded with silence; jitter under a tolerance is ignored and one gap is capped (the Mac slept mid-call). Multi-channel mics are reduced to their first channel.
- SIGTERM, SIGINT and Quit save the meeting as `transcribing`; launch recovers every unfinished meeting, ending it at its last audio write.
- `MeetingStore.save` writes a temp file and renames it: `.atomic` stages in `TemporaryItems`, which the sandboxed gate can't write. Background work changes meetings only through `MeetingStore.update`, one field at a time: whole-meeting saves once clobbered each other and left meetings stuck `recording`.

## WhatsApp: your side in a helper process (2026-12-06)

`CallRecorder.swift` (`MicHelper`)

- During a WhatsApp call the built-in mic becomes a raw 3-channel array at -83 dB; only voice processing gives your voice back (-46 dB). Voice processing stopped the call tap in its own process, so the mic runs in a copy of Eavesdropper (`--mic-helper`) that starts first and dies with its parent.
- A call is mic and speakers at once: voice notes use one. Bundle IDs are matched by prefix so helper processes count.
- An invite titles a WhatsApp call only if it mentions WhatsApp: these calls are usually unplanned.
- The test call's far side is `tests/support/whatsapp_guest.ts`, a web guest whose fake mic plays test speech. Chrome's audio sandbox can't open the WAV, so it runs with that sandbox off.

## Lanes and their defaults (2026-12-06)

`Lanes.swift`

- Switches are stored only when changed; defaults are code (`CallApp.defaultLane`). Zoom and Meet were briefly off by default; they're back on, sound only, because David wants every call transcribed without thinking about it.

## Filming is a separate file, merged after the call (2026-12-06)

`ScreenRecorder.swift`, `RecordingFiles.swift`

- ScreenCaptureKit writes picture only, as fragmented `screen.mov` on the audio's host-time origin. `finishVideo` copies picture and both sides into `video.mov` without re-encoding, and deletes `screen.mov` only after the result reads back whole.
- Only the call app's windows are filmed, so other apps never reach the video. 15 fps HEVC at most 1920 px keeps an hour near 1 GB; frame sizes stay even for the encoder.

## Every call finishes itself, into Google Drive (2026-12-06)

`Finish.swift`, `Drive.swift`

- Drive by its desktop folder, not its API: the recorder keeps no network entitlement and writes into `~/Library/CloudStorage/GoogleDrive-*/My Drive`; Drive for desktop uploads. The copy is `<id>.saving` until whole. `defaults write com.djdk.eavesdropper drive.folder <path>` overrides the folder.
- An unanswered outgoing WhatsApp call was saved empty and copied to Drive; a transcribed call with no speech now goes to the Trash.

## Permissions are Eavesdropper's, whoever runs it (2026-12-06)

`OwnPermissions.swift`, `main.swift`

- macOS charges permissions to the responsible process: for a binary started from a shell, the terminal. Every `--mode` re-spawns itself with `responsibility_spawnattrs_setdisclaim` so grants name Eavesdropper; the worker `kill -9`s itself when its relay dies.
- Scripts read meetings through the app (`--meetings`, `--inspect`), never its container. `--inspect` writes -999 dB for silence because JSON has no -inf.
- `--control start|stop` is a distributed notification: only local processes can send one, unlike a URL scheme.

## Notes, diarization and detection

`Summarizer.swift`, `Summary.swift`, `Diarizer.swift`, `CallDetector.swift`

- `SystemLanguageModel` reads ~4,096 tokens, so transcripts are condensed in ~6,000-character parts until they fit; a round that stops shrinking keeps what fits. One request at a time: parallel parts were no faster. Never the cloud variant.
- Each call line goes to the voice that talks most during it, else the nearest turn; voices are numbered by first appearance. Without the bundled models, lines stay `Others`.
- 1 s polls; 4 hits start a call and 3 misses end it, so brief gaps don't split a recording. Zoom touches audio only in a meeting.

## Stable signing and reproducible releases

`scripts/build.py`

- macOS keys privacy grants on identifier and certificate, so installs are signed with the local "DJDK Local Code Signing" certificate; ad-hoc signing reset grants every build.
- A certificate signature embeds its time, so releases are ad-hoc signed and built twice; the two apps must be byte-identical.

## HISTORY.md merges by union (2026-12-07)

`.gitattributes`

- Every change appends a section here, so whenever one in-flight branch landed, the next conflicted in this file and `land` ejected it; force push is denied, so the fix was a rebase under a new branch name. `HISTORY.md merge=union` keeps both sides' lines (development directive 25); two sections appended at once may lose the blank line between them.

## Menu naming, Local lane and icon (2026-12-13)

`main.swift`, `Lanes.swift`, `CallRecorder.swift`, `SpyIcon.swift`

- Start Listening became the Local lane (first in Lanes) with the same Record Calls and Record Video switches; Start Recording honors both, so video-only works. `CallRecorder(audio:)` skips mic and call capture when Record Calls is off.
- The Drive folder for Local stays `Start Listening` so earlier recordings keep one folder.
- The icon is drawn for 18 pt at 2x and checked at real pixel size: details drawn at 16x zoom (eyes, smile) blurred in the menu bar, so shapes are bold and few.

## Collapsed lanes, Transcript heading, version first (2026-12-20)

`TranscriptsView.swift`, `main.swift`

- Recording lists grow fast, so each lane in the sidebar starts collapsed (state is per window). The transcript gets a `Transcript` heading like `Summary`. The version is the menu's first line: David's convention for every menu.

## FR-1 marked done on real calls (2026-12-20)

`PRODUCT.md`

- David set FR-1 to `done` from his own WhatsApp recordings (`video.mov` plus both sound sides) instead of waiting on `tests/e2e/fr1.py`. The script's live lines (a Meet call, a crash mid-call) are unchecked.
## Mixed Korean and English transcripts (2026-12-20)

`Whisper.swift`, `Chunks.swift`, `scripts/swift.py`, `scripts/inputs.py`

- SpeechTranscriber takes one locale per run and its Korean model never installs from a binary: a real Korean call came out as garbled English. Whisper detects language per window and writes each in its own script.
- whisper.cpp 1.8.2 and `ggml-large-v3-turbo-q5_0` (574 MB) are pinned by sha256 and downloaded at build like the diarizer models. CPU with Accelerate only: Metal needs a shader build the graph lacks, and the CPU runs 90 s of audio in ~30 s, enough for work done after the call. `swift.py` got a `native` module kind that compiles each C and C++ file in parallel into one static library.
- Short chunks cost a full 30 s encoder pass each (90 s of audio took 518 s as 30 chunks), so chunks are packed into windows of up to 28 s. A pause-split chunk Whisper returns nothing for is decoded alone: a lone English sentence between Korean ones was dropped otherwise.
- Prompting with a mixed-language sample (`EavesdropperWhisperPrompt`, from `pyproject.toml`) keeps English words in Latin letters; without it Whisper omits them or writes Hangul phonetics. Words outside the prompt's style can still be lost.
- 6 threads (performance cores minus 2): more made it slower.
- Compiled at `-O3` in debug builds too: at `-O1` ggml ran 10 times slower.

## Whisper on Metal, in a child process (2026-12-21)

`Whisper.swift`, `Transcriber.swift`, `Chunks.swift`, `scripts/swift.py`

- Metal (embedded shader, compiled on first use, ~8 s) took 90 s of audio from 78 s to 6 s. whisper.cpp's Objective-C files must compile without ARC: they manage memory by hand.
- Releasing the model in-process left 215 MB resident (Metal and CoreML runtimes keep caches), against 15 MB idle. Each track's transcription and diarization now runs in a child `--transcribe --json`, one after the other, and exits. The menu app peaks at ~38 MB while recording and returns to ~24 MB.
- The mixed-language prompt applies only to windows detected as Korean. On English audio it dropped whole sentences and wrote Korean lines (live test: 50% of words heard).
- Line starts use DTW token timestamps, which need flash attention off (2.5× slower on this audio). Without them a window that began in room noise put a line 8.7 s early; whisper.cpp's cheaper timestamps also lost a repeated line. Slower in the background beats a transcript that misorders the two sides.
- Loops (a line of 8+ characters repeated 3+ times in a track), sound-effect tags and segments under 0.35 mean token probability (0.6 for re-decoded gaps) are dropped.

## The build moves into a Makefile (2026-12-21)

`Makefile`, `Config/`, `scripts/build.py`, `scripts/inputs.py`

- The Swift build graph, bundle assembly and signing were 900 lines of Python that re-implemented `make`: a dependency graph, parallel jobs, a fingerprint cache. They are now one `Makefile` on the Command Line Tools. Python keeps what `make` cannot: pinned downloads, the signing identity, isolation checks, install and release.
- Xcode was evaluated and not adopted. It would add a 12 GB install and `xcodebuild`, which this app's needs (no asset catalogs, no precompiled shaders, no notarization) do not use, and SwiftPM's default build already fails on this Swift. `DEVELOPER_DIR` defaults to the Command Line Tools so an installed Xcode, or an unaccepted Xcode license, cannot change the pinned toolchain.
- whisper.cpp is the upstream release xcframework, pinned by sha256 and embedded and signed as `Contents/Frameworks/whisper.framework`. It replaces the 20 files compiled by hand and the embedded-shader code. On the same real call the output was identical to the hand-built library (15 lines, 147 Hangul characters, 61 s). The framework also tries to load a Core ML encoder next to the model, fails and falls back; the log line is harmless.
- Dropped: the fingerprint store that restored outputs after a branch switch (`make` rebuilds a module whose files changed), and byte-identical releases. The gate stays under budget without the first (cold 68 s of 150, warm 1.8 s of 15) and the second only matters when others verify a checksum. Releases are signed with the local identity, so macOS privacy grants carry over a reinstall.
- Info.plists and entitlements are plain files in `Config/` instead of tables in `pyproject.toml`.

## Unsure words and glosses (2026-12-21)

`Gloss.swift` (Core and app), `Whisper.swift`, `TranscriptsView.swift`

- An unsure word is one whose weakest token has under 50% probability. Whisper tokens can split a Korean character across two tokens, so words are rebuilt from bytes before they are judged; punctuation tokens do not count. On the 2026-12-13 call this flagged the garbled `Á átula` and the misheard place names `시아트에` and `벤커버트`.
- Flags live on `TranscriptLine.unsure` (optional, so older meetings still load). `transcriptText` ignores them: summaries, `notes.md` and the Drive copy are unchanged.
- Glosses use `TranslationSession(installedSource:target:)`, which needs no on-screen prompt and works under the recorder's sandbox with no network entitlement. Words are translated one at a time, batched 100 per call, and cached for the session. The pair is chosen by script (Hangul or Latin), not by a language detector, which is unreliable on one word.
- Translating a word alone loses its sentence: `비와` became "Rain and", `비만` "corpulence". Translating the line and aligning words back would fit better and was left out.
- Language detection on the faint other side of the 2026-12-20 call picked Icelandic for several windows. Only Korean and English are expected (`EavesdropperWhisperLanguages`), so a window detected as anything else is decoded again as English. The result is the model guessing at faint audio, and its words show as unsure.
- Glosses stream in as they are translated (about 4 words a second, which parallel sessions did not speed up) and are cached forever in `glosses.json` in the app's Application Support folder: a word's translation does not depend on the meeting. The first version published only after all 509 words of a call finished, so the page looked mostly unglossed for about 2 minutes.
- A segment can start on half of a Korean character; the replacement character it leaves is removed.
- Glosses fit the sentence: each line is translated whole (Translation framework), and Apple's on-device model, given the sentence, its translation and the foreign words, answers `word = meaning`. `비` came out as "raining" and `얼굴이` as "face" where single-word translation gave "rain and" and nothing useful. A plain-text answer is parsed instead of using `@Generable`, so no macro plugin is needed in the build. Meanings are cut to four words so they fit above the word. A line costs ~1 to 2 s to translate and ~2 to 3 s to align; the next line's translation starts while the model works on this one. Results are cached by line text (`line-glosses.json`) and a failed call is retried once and, if it fails again, tried again next time the page opens.
- Glosses cover content words only. David's read of the first sentence-level version: particles, endings and repeated "eat"s are noise; the aim is to understand each word in context with correct grammar, not a literal transliteration of every part. The prompt now asks for one to three words in the sentence's form and a dash for particles, endings, fillers and connectives. The parser matches answers by the number sent (the model sometimes rewrites the word itself), accepts `=`, `-` or `:` as the separator, cuts a meaning at its first full stop, dash or bracket, and drops grammar labels ("pronoun"), function words and interjections. Wording matters: telling the model "do not translate grammar" made it write parts of speech, and an example with an empty answer made it blank whole lines. The line cache is now `line-glosses-2.json`, so lines glossed under the old rules are redone.
- Glosses are off behind a flag (`EavesdropperGloss`, false). Even with sentence context and grammar filtered out, they read as word-for-word transliteration, so the Gloss menu is hidden and nothing is translated until the approach changes. The code stays.
