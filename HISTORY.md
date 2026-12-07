# History

Why Eavesdropper's code is the way it is. The code has no comments; the reasons live here, one section per decision.

## Repo layout follows template-py (2026-12-07)

`scripts/`, `src/swift/`, `tests/`, `config/`, `pyproject.toml`

- The repo had grown five root build scripts (`build.sh`, `build-app.sh`, `release.sh`, `verify.sh`, `verify-reproducible.sh`), a 200-line bash gate, three live-test scripts at the root and an orphaned `test/` folder. It now has the djdk-inc/template-py shape: code in `src/swift/`, tests in `tests/`, config in `config/`, one Python entry per job in `scripts/`, one config home in `pyproject.toml`. `./build.sh` stays as a one-line shim because every djdk-inc Mac app answers to `./build.sh test|install|release`.
- The version moved from `VERSION` into `pyproject.toml`, and the Swift pin from `.swift-toolchain` into `[tool.eavesdropper]`, so each lives in one place (directive 11).
- The live tests share one driver (`tests/support/app.py`) and one fixture (`tests/fixtures/e2e.toml`) instead of three copies of the same helpers. `tests/e2e/fr1.py` reads FR-1's acceptance lines from `PRODUCT.md` rather than a pasted copy.
- Kokoro test speech runs in the project environment (`uv sync --group speech`, Python 3.14) instead of a second venv driven through a subprocess script.
- The WhatsApp web guest moved from `.mjs` to TypeScript on Bun (directive 03), and asks Chrome for an OS-assigned DevTools port (`--remote-debugging-port=0`, read back from `DevToolsActivePort`) instead of a random port window (directive 23).
- The hook stays `.githooks/pre-push` with `core.hooksPath` (directive 25 allows it) rather than lefthook: switching means unsetting `core.hooksPath` in the shared git config, which the settings deny to agents.
- Not adopted from the template, each for want of a failure it would prevent here: semgrep, zizmor and pip-audit (no workflows, no runtime Python dependencies), the Claude Code guard/stop hooks, `land.py`, `goal.py`, `worktree.py`.

## One Swift build graph, no SwiftPM

`scripts/swift.py`

- SwiftPM can't build inside the Claude Code sandbox: Foundation writes its atomic files through `/var/folders/.../TemporaryItems`, which the sandbox denies, and agents push from there. The gate therefore compiled with `swiftc` and `clang` directly, mirroring `Package.swift` by hand and failing when `Package.swift`'s hash changed. Two definitions of one build graph is the drift directive 11 names.
- Now `scripts/swift.py` is the only definition. The gate builds debug from it, and the app and releases build release (`-O -wmo`) from it; `Package.swift` is gone. Independent modules compile at once. Warm debug build of every target: ~23 s; release: ~30 s.
- The release build used to run under `sandbox-exec` with network denied. With no package resolution there is nothing to fetch, so hermeticity now rests on every input being in the repo.
- SwiftPM also needed `--build-system native` under the Command Line Tools; calling the compilers directly removes that workaround.

## Isolation: a sandboxed recorder and a networked helper

`config/Eavesdropper.entitlements`, `src/swift/EavesdropperCalendar`, `src/swift/Eavesdropper/CalendarClient.swift`

- Audio and transcripts must not be able to leave the Mac, so the process that holds them has no network entitlement, checked on the built app and at runtime (`--network-selftest`).
- Calendar titles need the network, so a separate helper app fetches the feed and hands over metadata only, through a file the recorder may read but not write.
- The recorder asks the helper for a fresh snapshot (up to 30 s), then falls back to one under a day old, else a timestamp title.
- Apple Events go only to the listed browsers, to read tab URLs; querying only browsers with active audio, and never a browser that isn't running, keeps the query from launching one.

## Recordings stay on the wall clock and survive a crash

`src/swift/Eavesdropper/CallRecorder.swift`, `src/swift/EavesdropperCore/Timeline.swift`, `src/swift/Eavesdropper/RecordingFiles.swift`

- `.m4a` is unreadable after a hard kill; CAF isn't (a measured kill kept 2.8 of 3 s). Recordings are CAF until transcribed, then compressed, and the `.caf` is deleted only once the `.m4a` reads back at full length.
- The system-audio tap skips cycles (23 s lost in a 263 s call). Appending only what arrives pulled everything after a gap earlier than it happened, so gaps are padded with silence; jitter under a tolerance is ignored, and one gap is capped (the Mac slept mid-call).
- A mic arriving with several channels (a mic array, voice processing) is reduced to its first channel to fit a mono file.
- SIGTERM, SIGINT and Quit save the meeting as `transcribing`; launch recovers every `recording`/`transcribing` meeting, ending it at its last audio write.
- `MeetingStore.save` writes a temp file beside `meeting.json` and renames it, instead of `.atomic`: in a sandboxed process `.atomic` stages in `TemporaryItems`, which a sandboxed shell (the gate) can't write. Background work changes meetings only through `MeetingStore.update`, one field at a time: whole-meeting saves from calendar lookup and transcription once clobbered each other and left meetings stuck `recording`.

## WhatsApp: your side in a helper process (2026-12-06)

`src/swift/Eavesdropper/CallRecorder.swift` (`MicHelper`)

- During a WhatsApp call the built-in mic turns into a raw 3-channel array at -83 dB; only voice processing gives your voice back (-46 dB). Voice processing reconfigures its own process's audio, which stopped the call tap there (0.5 s of an 84 s call side). So the mic runs in a copy of Eavesdropper (`--mic-helper`), started first and waited on until its mic runs, then the tap starts. Measured on a live call: both sides 13.5 s of 12 s requested plus start-up, mic -55 dB. The helper dies with its parent.
- A call is detected by mic and speakers at once: WhatsApp records a voice note with the mic alone and plays one with the speakers alone. Bundle IDs `net.whatsapp.WhatsApp` and `desktop.WhatsApp` are matched by prefix so helper processes count.
- A WhatsApp call is usually unplanned, so it takes an invite only when the invite mentions WhatsApp.
- The test call's far side is generated: `tests/support/whatsapp_guest.ts` joins a call link as a web guest whose fake mic plays the test speech. Chrome's audio service sandbox can't open the WAV (the fake mic then sends -180 dB silence), so it runs with that sandbox off.

## Lanes and their defaults (2026-12-06)

`src/swift/EavesdropperCore/Lanes.swift`

- Each call app is a lane with Record Calls and Record Video switches, stored as `lane.<app>.record` / `.video` only when changed; defaults are code (`CallApp.defaultLane`).
- Zoom and Meet were briefly off by default, so an interview recording couldn't look like cheating; they're back on, sound only, because David wants every call transcribed and summarized without thinking about it. Switching a lane off still ignores its calls.

## Filming is a separate file, merged after the call (2026-12-06)

`src/swift/Eavesdropper/ScreenRecorder.swift`, `src/swift/Eavesdropper/RecordingFiles.swift`

- The audio path stays as it was; ScreenCaptureKit writes picture only, as a fragmented `screen.mov` (10 s fragments) whose timeline starts at the audio's host-time origin. `finishVideo` copies picture and both sides into `video.mov` without re-encoding and deletes `screen.mov` only after the result reads back at full length.
- Only the call app's windows are filmed, on the display showing most of them, so other apps never reach the video. 15 fps HEVC at most 1920 px wide keeps an hour near 1 GB; frame sizes stay even because encoders need it.
- Screen Recording is asked at launch when any lane films, not when the first call starts.

## Every call finishes itself, into Google Drive (2026-12-06)

`src/swift/Eavesdropper/Finish.swift`, `src/swift/EavesdropperCore/Drive.swift`

- After transcription: notes, `audio.m4a`, `notes.md`, then the Drive copy. Each step that fails is logged and the rest run.
- Drive by its desktop folder, not its API: the recorder keeps no network entitlement, writes into `~/Library/CloudStorage/GoogleDrive-*/My Drive` (a read-write sandbox exception), and Drive for desktop uploads. The copy is written to `<id>.saving` and renamed when whole, so Drive never uploads half a meeting under its real name. `defaults write com.djdk.eavesdropper drive.folder <path>` overrides the folder.
- An outgoing WhatsApp call is a call while it rings, so one nobody answered was saved with an empty transcript and copied to Drive. A transcribed call with no speech now goes to the Trash; Start Listening and failed transcriptions are kept.

## Permissions are Eavesdropper's, whoever runs it (2026-12-06)

`src/swift/Eavesdropper/OwnPermissions.swift`, `src/swift/Eavesdropper/main.swift`

- macOS charges Microphone, Screen Recording, System Audio Recording and Automation to the responsible process: for a binary started from a shell, the terminal or agent. Any `--mode` re-spawns itself with `responsibility_spawnattrs_setdisclaim`, so prompts and grants name Eavesdropper. The first copy relays stdio, signals and exit status; the worker `kill -9`s itself when the relay dies, so a forced-quit test still stops the recording mid-write.
- Scripts read meetings through the app (`--meetings`, `--inspect`), never its container, which macOS guards as Eavesdropper's data. `--inspect` writes -999 dB for pure silence because JSON has no -inf.
- `--control start|stop` uses a distributed notification: only processes on this Mac can send one, unlike a URL scheme a web page could open.

## Notes from the on-device model

`src/swift/Eavesdropper/Summarizer.swift`, `src/swift/EavesdropperCore/Summary.swift`

- `SystemLanguageModel` reads about 4,096 tokens, so transcripts are condensed in ~6,000-character parts (~1,500 tokens, leaving room for instructions and the answer), round after round until they fit one request; a round that stops shrinking keeps what fits rather than loop.
- Requests run one at a time: macOS runs one on-device request at a time, and parallel parts measured no faster.
- Never the cloud variant (`PrivateCloudComputeLanguageModel`).

## Speaker diarization is vendored

`src/swift/Vendor/FluidAudio`, `models/speaker-diarization`, `src/swift/Eavesdropper/Diarizer.swift`

- Nothing is fetched at build or run time, so the diarizer code and model live in the repo, copied into the app bundle. Outside the bundle, diarization is unavailable and lines stay `Others`.
- Each call line goes to the voice that talks most during it, or the nearest turn when none overlaps; voices are numbered in order of first appearance.

## Detection timing

`src/swift/EavesdropperCore/CallDetector.swift`, `src/swift/Eavesdropper/main.swift`

- 1 s polls; a call starts after 4 consecutive hits and ends after 3 misses, so brief audio gaps don't split a recording.
- Zoom touches audio only in a meeting, so audio use alone marks a Zoom app call. For the Zoom app, the call's URL is the `zoom.us/j/<id>` tab the calendar link opened before handing off.

## Stable signing and reproducible releases

`scripts/build.py`

- macOS keys privacy grants on `identifier "com.djdk.eavesdropper" and certificate leaf`. Every install is signed with the local "DJDK Local Code Signing" certificate, created and trusted on first build, so grants survive rebuilds; ad-hoc signing reset them every time.
- A certificate signature embeds its signing time, so releases are ad-hoc signed and built twice; the two apps must be byte-identical.

## Landed before a Mac build (2026-12-06)

- FR-1 was written in a Linux cloud session: the core logic and its checks compiled and ran there, but the recorder (ScreenCaptureKit, AppKit) only compiles on macOS. David authorized landing through the In Flight board; the live FR-1 lines remain.
