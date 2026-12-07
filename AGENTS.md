# AGENTS.md

How Eavesdropper is built, where its pieces come from, and what "shippable" means. Read this before changing anything.

## What it is

A macOS menu bar app that notices Zoom, Google Meet and WhatsApp calls, records both sides on this Mac (and films the call's windows, per lane), transcribes them on-device, labels speakers by voice, and titles each meeting from its Google Calendar invite. It never joins calls. Feature requests are queued in `PRODUCT.md`.

## Isolation model (the core invariant)

Two processes with one-way data flow:

| Process | Holds | Network | Enforced by |
|---|---|---|---|
| `Eavesdropper.app` (recorder) | Audio, video, transcripts, speaker labels, UI | **None** | App Sandbox (`Eavesdropper.entitlements`, no `network.client`/`network.server`) |
| `Eavesdropper Calendar.app` (helper, in `Contents/Helpers`) | Invite metadata only | Yes: `gcloud` + the private iCal URL | Code review; it never receives meeting data |

- The helper writes `~/Library/Application Support/Eavesdropper Calendar/calendar.json`. The recorder may only **read** that folder.
- Meeting data lives in the recorder's container: `~/Library/Containers/com.djdk.eavesdropper/Data/Recordings/Eavesdropper/<meeting>/` (`meeting.json`, `mic.m4a`, `call.m4a`, and `video.mov` for a filmed call). macOS keeps other apps out of containers.
- These stay true with every change:
  - The recorder target (`Sources/Eavesdropper`) has no network access. Its only networking code is `--network-selftest`, which must fail.
  - Any network need goes in `Sources/EavesdropperCalendar` and carries metadata only.
  - `verify.sh` passes: the recorder is sandboxed, has no network entitlement, and can't reach the network by hostname or raw IP.

## Layout

| Path | What |
|---|---|
| `Sources/EavesdropperCore` | Pure logic, no system access: call detection, lanes and their switches, which apps to film, iCal parsing and invite matching, meeting model and store, speaker labelling, calendar snapshot |
| `Sources/Eavesdropper` | The recorder: Core Audio capture, ScreenCaptureKit filming (`ScreenRecorder.swift`), transcription, diarization, menu bar and window |
| `Sources/EavesdropperCalendar` | The networked calendar helper |
| `Sources/DetectorChecks` | Offline checks for Core (`swift run DetectorChecks`) |
| `Vendor/FluidAudio` | Trimmed copy of FluidAudio's offline diarizer (see `NOTICE` for what changed) |
| `Models/speaker-diarization` | Core ML diarization model, bundled into the app |
| `Eavesdropper.entitlements` | The recorder's sandbox contract |
| `VERSION`, `.swift-toolchain` | Release version; pinned compiler |

## Development process

- **Local first.** The build-and-debug loop runs on fixtures with no network and no cost. Core logic gets a check in `DetectorChecks` before it ships.
- **Branches and worktrees.** Work happens on a branch in its own git worktree, never in the main checkout. Finished work is pushed (the push runs the gate) and goes to `main` through `land` (see Gate), as soon as it's verified (no need to ask).
- **No new dependencies.** `Package.swift` has no external packages, and nothing is fetched at build time or run time. Outside code is vendored with its license and a NOTICE of changes; models live in `Models/` with provenance.
- **Crash safety.** Audio is recorded as uncompressed CAF, which stays readable after a hard kill; `.m4a` doesn't. It's compressed to `.m4a` after transcription. Video is written as a fragmented `screen.mov` (10 s fragments, readable after a hard kill) and merged with both audio sides into `video.mov` after transcription (`finishVideo`), which deletes `screen.mov` only once the merge reads back at full length. Picture and sound share one host-time origin, so they line up. SIGTERM, SIGINT and Quit save the meeting as `transcribing`, and launch recovers every `recording`/`transcribing` meeting (`recoverUnfinished`). Background work changes meetings only through `MeetingStore.update`, one field at a time, never by saving a stale copy.
- **Don't rebuild over a running app.** Replacing the bundle under a running process invalidates its signature, and macOS then hands it silent audio. `./build.sh install` quits the app before replacing it.
- **Stable signing.** Every build is signed with the local "DJDK Local Code Signing" certificate (`./build.sh` creates and trusts it on first run; override with `CODESIGN_IDENTITY`). macOS keys privacy grants on `identifier "com.djdk.eavesdropper" and certificate leaf`, so grants survive rebuilds. Never sign ad-hoc (`--sign -`) and never change the bundle identifiers: either resets every grant. `build-app.sh` falls back to ad-hoc with a warning only when the certificate is missing. Releases and `verify-reproducible.sh` sign ad-hoc on purpose (`CODESIGN_IDENTITY=-`): a certificate signature embeds its signing time, so only ad-hoc builds are byte-identical.

## Gate

There is no CI (development directive 25). The pre-push hook is the gate.

- `git push` runs `.githooks/pre-push`, which runs `.githooks/check`, steps in parallel: secrets (gitleaks) ‖ script syntax ‖ `Eavesdropper.entitlements` contract ‖ `Package.swift` drift ‖ every target built (debug, swiftc/clang, every core) ‖ DetectorChecks once Core is built. It prints `selection: none|partial|full` (docs: nothing; DetectorChecks or a live-test script alone: that file; anything else: everything) and `ok`/`FAIL` per step.
- Never skip it: `--no-verify`, `LEFTHOOK=0` and `core.hooksPath` overrides are denied in `.claude/settings.json`. A SessionStart hook sets `core.hooksPath=.githooks`.
- `main` moves only through `land <branch...>`: it rebases each branch onto `origin/main`, runs this hook on the combined tree, and fast-forwards `main` only when green; a conflicting or red branch is ejected and the rest land. Direct and force pushes to `main` are denied.
- A pushed, green branch is ready to land.
- A push of only deletes, notes or tags skips the gate. A green push of a clean HEAD writes the gate record
  `<git common dir>/land/gate/<sha>` that `land --auto` reads.
- The gate builds with `swiftc`, not SwiftPM: SwiftPM can't build inside the Claude Code sandbox. A `Package.swift` change fails the gate until `.githooks/check` mirrors it. The hermetic release build, `verify.sh` and `verify-reproducible.sh` stay release checks (`./build.sh install`, `./release.sh`); the live tests need the installed app, mic and speakers.

## How to operate

Same three commands as every djdk-inc Mac app (Campfire, Zen):

```bash
./build.sh test             # logic checks (DetectorChecks)
.githooks/check --all       # the gate (git push runs it): every target built and DetectorChecks, in parallel
./build.sh                  # hermetic release build → dist/Eavesdropper.app (network denied during the build)
./build.sh install          # test + build + verify.sh, quit the running app, replace /Applications/Eavesdropper.app, launch
```

Underneath, and for releases:

```bash
./build-app.sh              # the hermetic build itself (APP= sets the output; default dist/Eavesdropper.app)
./verify.sh                 # logic checks + isolation checks on the built app
./verify-reproducible.sh    # two clean builds must be byte-identical
./release.sh                # tag v$(cat VERSION) and publish a GitHub release (from a clean, synced main)
./live-test.py --rounds 3   # end-to-end on the installed /Applications/Eavesdropper.app
```

Diagnostic modes on the built binary (`Eavesdropper.app/Contents/MacOS/Eavesdropper`), all running inside the sandbox:

| Flag | Shows |
|---|---|
| `--version` | The stamped version, build number and commit |
| `--probe` | What call detection sees right now, each lane's switches, and which apps a call would film |
| `--calendar [meeting URL]` | Runs the helper and shows which invite would match |
| `--transcribe - [--speakers] < file.m4a` | The transcript of audio on stdin (the sandbox can't open arbitrary paths) |
| `--listen-for <seconds> [--video]` | What Start Listening does, headless: records all system audio plus the mic (and with `--video`, the screen), then transcribes and saves |
| `--record <pid> <seconds> <folder> [--video]` | Records one process's sound plus the mic (and with `--video`, its windows), as during a call |
| `--recover` | Finishes interrupted meetings (what launch does) and prints the outcome |
| `--summarize < meeting.json` | On-device notes for a saved meeting |
| `--render [meeting id] > page.png` | A PNG of a meeting's page as the window shows it (layout checks, README screenshot) |
| `--inspect <meeting id prefix \| newest>` | One JSON line about a saved meeting's files: status, transcript lines, each audio side's length, the video's file, length and track counts (`fr1-live-test.py` reads it) |
| `--network-selftest` | Must report both targets blocked |
| `--control start\|stop` | Tells the running app to Start or Stop Listening, exactly as the menu item does (local distributed notification; web pages can't send one) |

## Resources

| Need | Where |
|---|---|
| Compiler | Xcode Command Line Tools, Swift version in `.swift-toolchain`. `build-app.sh` refuses others unless `ALLOW_TOOLCHAIN_MISMATCH=1`. SwiftPM's default build system fails under the CLT, so builds use `--build-system native` |
| Calendar feed | `GOOGLE_CALENDAR_ICS_URL` in GCP Secret Manager (project `djdk-inc`), read by the helper through the user's `gcloud` login. Never stored or committed |
| Diarization code | FluidAudio v0.18.4 (commit `e0c6103b`), Apache-2.0. To update: copy the same subset from a new upstream tag and re-apply the changes listed in `Vendor/FluidAudio/NOTICE` |
| Diarization model | `FluidInference/speaker-diarization-coreml` (Hugging Face), snapshot `1ed7a66`. Converted from `pyannote/speaker-diarization-community-1`, CC-BY-4.0. File hashes are in `Models/speaker-diarization/provenance.json` |
| Summaries | macOS's built-in on-device model (`FoundationModels`, `SystemLanguageModel.default`): nothing to bundle, no network, works in the sandbox. It reads about 4,096 tokens at once, so transcripts are condensed in ~6,000-character parts first (`transcriptChunks`). Requests run one at a time, since parallel requests measured no faster |
| Test speech | Kokoro-82M (Apache-2.0), a local neural TTS, for human-sounding test meetings; test-only, never bundled. Setup: `uv venv .venv --python 3.12 && uv pip install --python .venv/bin/python kokoro-onnx soundfile`, then `kokoro-v1.0.int8.onnx` (sha256 `6e742170…06cb`) and `voices-v1.0.bin` (sha256 `bca610b8…bf7d`) from github.com/thewh1teagle/kokoro-onnx release `model-files-v1.0` into `.models/kokoro/`. macOS `say` voices are too robotic to stand in for real meetings. Dialogues are in `test/dialogues.json` |
| Live end-to-end test | Open a Meet room tab in Chrome (Meet's pre-join screen counts as a call) and play the test conversation in another Chrome tab. The app should record, transcribe and label it. The mic also records the room |
| FR-1 live checks | `./fr1-live-test.py [--whatsapp] [--meet] [--window-ok]` checks each FR-1 acceptance line on the installed app and prints `PASS/FAIL/SKIP FR-1: <line>`, then `FR-1 LIVE: PASS n/n` or `FAIL`, and writes `fr1-live-result.json`. Without flags it needs no one at the Mac: version, lane defaults, filmed Start Listening merged into `video.mov`, crash recovery. `--whatsapp` and `--meet` ask you to place a call and hang up |
| End-to-end, per lane | `./e2e.py --lane listen\|zoom\|meet\|whatsapp` watches the installed app handle a real call by itself: it notices the call, records both sides (films it when the lane's Record Video is on), transcribes, summarizes, mixes `audio.m4a`, writes `notes.md` and copies the meeting to `My Drive/Eavesdropper/<lane>/`. `listen` is automatic; for the others, start the call when asked and hang up when told. Scores append to `evals/e2e.jsonl` |
| WhatsApp with a far side | `./e2e.py --lane whatsapp --whatsapp-link <call link>`: join the link in WhatsApp, approve the web guest it sends (`test/whatsapp_guest.mjs`: a throwaway Chrome whose fake mic speaks the script), end the call when told. A 1:1 call needs a second account, so it is checked after a real one instead (next row) |
| A real call, after the fact | `./e2e.py --check newest` (or a meeting id): both sides ran the whole call and were heard, both voices are in the transcript, notes, video and the Drive copy are there. Prints lengths, loudness and line counts, never what was said |
| Live manual-recording test | `./live-test.py [--rounds N] [--seed N]` generates a fresh meeting per round (random dialogue and voices), drives the installed app through `--control`, plays it twice with a silent gap, and passes when the meeting is done, both recordings match its length, the call side is labeled and heard ≥80% of the words, and the two sides line up within 2 s. Runs from any terminal or agent: the app's command-line modes re-launch themselves on Eavesdropper's own permissions, and the script reads meetings through `--meetings` / `--inspect`, never the app's container |

## Shipping

A version is shippable when:

- `VERSION` is bumped (semver) and has no existing `v<VERSION>` tag.
- `./verify.sh` and `./verify-reproducible.sh` pass on the commit being released.
- A live call has been recorded end to end with the build: both sides captured, transcript and speaker labels present, and the calendar title matched (or the timestamp fallback). A filmed call's `video.mov` plays with both sides of the sound in step with the picture.
- README and this file describe the shipped behaviour, including known limits.
- `./release.sh` has published the GitHub release: the zip, its SHA-256, and the tag on the released `main` commit.
