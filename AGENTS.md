# Project instructions

The agent brief for Eavesdropper. `CLAUDE.md` is a one-line shim to this file. Product truth lives in `PRODUCT.md`; the reasons behind the code live in `HISTORY.md`. The rules come from [djdk-inc/development](https://github.com/djdk-inc/development); `enforcement.toml` maps each directive to what enforces it here.

## What this project is

A macOS menu bar app (Swift) that notices Zoom, Meet and WhatsApp calls, records and films them on this Mac, transcribes and summarizes them on-device, and copies each meeting to Google Drive. The build, gate, release and live tests are Python.

## Isolation (the invariant every change keeps)

| Process | Holds | Network |
|---|---|---|
| `Eavesdropper.app` (recorder) | Audio, video, transcripts, notes, UI | None: App Sandbox, no network entitlement (`config/Eavesdropper.entitlements`) |
| `Eavesdropper Calendar.app` (in `Contents/Helpers`) | Invite metadata only | Yes: `gcloud` and the private iCal URL |

- The recorder (`src/swift/Eavesdropper`) has no networking code except `--network-selftest`, which must fail. Any network need goes in `src/swift/EavesdropperCalendar` and carries metadata only.
- The helper writes `~/Library/Application Support/Eavesdropper Calendar/calendar.json`; the recorder only reads that folder.
- `./build.sh verify` and `tests/conformance/test_isolation.py` hold this.

## Layout

| Path | What |
|---|---|
| `src/swift/EavesdropperCore` | Pure logic: call detection, lanes, iCal parsing and invite matching, meeting model and store, speaker labels, notes text |
| `src/swift/Eavesdropper` | The recorder: audio capture, filming, transcription, diarization, menu bar, window |
| `src/swift/EavesdropperCalendar` | The networked calendar helper |
| `src/swift/Vendor/FluidAudio` | Trimmed FluidAudio diarizer (changes in its `NOTICE`) |
| `models/speaker-diarization` | Core ML diarization model, bundled into the app (hashes in `provenance.json`) |
| `config/` | Entitlements and Info.plist keys (bundle IDs, permission wording) |
| `scripts/swift.py` | The one Swift build graph: gate, app build and release all use it |
| `scripts/build.py` | Build, install, verify and release (`./build.sh` runs it) |
| `scripts/gate.py` | The pre-push gate |
| `tests/swift/DetectorChecks` | Logic checks for Core |
| `tests/e2e/` | Live tests on the installed app |
| `tests/conformance/` | Checks on the repo itself |
| `tests/fixtures/`, `tests/support/` | Test data (`e2e.toml`, dialogues) and the shared app driver |
| `evals/e2e.jsonl` | Scores of every live lane run |

## Gate

- There is no CI (directive 25). `git push` runs `.githooks/pre-push`, which runs `scripts/gate` → `scripts/gate.py --pre-push`. A SessionStart hook sets `core.hooksPath=.githooks`.
- Never skip it: `.claude/settings.json` denies `--no-verify`, `LEFTHOOK=0`, `core.hooksPath` and pushing `main`. A pushed, green branch is ready to land; `main` moves only through `land <branch...>`.
- Steps run at once after `uv sync`: lint (ruff), pyright (strict), ast-grep (`rules/`), conformance (pytest), typescript (bun), gitleaks, and swift (`./build.sh checks`: every target built, DetectorChecks run).
- Selection (directive 23): documents, `assets/` and `evals/*.jsonl` run nothing; `tests/e2e|support|fixtures` alone skip the Swift step; anything else runs everything. A full run over `budgets.toml` is red.
- A push of only deletes, notes or tags skips the gate. A green push of a clean HEAD writes `<git common dir>/land/gate/<sha>` for `land --auto`.

## Rules

- Read `PRODUCT.md` and `HISTORY.md` before changing behavior. A user-visible change updates `PRODUCT.md` in the same change.
- No comments in code (Swift, Python, TypeScript); `rules/` enforces it, with `exception: <reason>` the only way out. Reasons go in `HISTORY.md`. Vendored code keeps its own.
- Python 3.14, typed (pyright strict), CLIs on Typer. TypeScript runs on Bun. One config home: `pyproject.toml` (version, toolchain pin, signing identity, ruff, pyright, pytest).
- No new Swift dependencies: nothing is fetched at build or run time. Outside code is vendored with its license and a NOTICE; models carry provenance.
- Never sign ad-hoc for installs and never change bundle identifiers: macOS keys privacy grants on identifier + certificate.
- Don't replace the app bundle under a running process (macOS then hands it silent audio); `./build.sh install` quits it first.
- Meetings change only through `MeetingStore.update`, one field at a time.
- Version lives only in `pyproject.toml` and moves only through `./build.sh release`: `minor` for a feature, `patch` for fixes. Never `x`.

## How to operate

```bash
./build.sh test               # the full gate
./build.sh checks             # Swift build + DetectorChecks only (~25 s)
./build.sh                    # dist/Eavesdropper.app, signed with "DJDK Local Code Signing"
./build.sh verify             # isolation checks on dist/Eavesdropper.app
./build.sh install            # gate, build, verify, replace /Applications/Eavesdropper.app, launch
./build.sh release minor      # or patch: see Releases
```

- Signing reads keychain trust settings, which the Claude Code sandbox hides: run `build`, `install` and `release` outside it.
- `--any-swift` builds with a Swift other than the pinned `[tool.eavesdropper] swift`.

Live tests, on the installed app (they play sound, use the mic and some ask for a call):

```bash
uv run python tests/e2e/lanes.py --lane listen         # also zoom, meet, whatsapp; scores to evals/e2e.jsonl
uv run python tests/e2e/lanes.py --check newest        # judge a real call after the fact
uv run python tests/e2e/listen.py --rounds 3           # generated meetings through Start Listening
uv run python tests/e2e/fr1.py --whatsapp --meet       # every FR-1 acceptance line, by name
```

The app's command-line modes (on `Eavesdropper.app/Contents/MacOS/Eavesdropper`) re-launch on Eavesdropper's own permissions:

| Flag | Does |
|---|---|
| `--version` | Version, build number, commit |
| `--probe` | What detection sees now, each lane's switches |
| `--meetings` / `--inspect <id\|newest>` | Saved meetings; one JSON line of a meeting's files, lengths, loudness, video tracks and `meeting.json` |
| `--control start\|stop` | Start or Stop Listening in the running app |
| `--lane <lane> <record\|video> <on\|off\|default>` | Flip a switch; prints what it was |
| `--listen-for <s> [--video]` / `--record <pid> <s> <folder> [--video] [--vp]` | Headless recording |
| `--recover` / `--finish <id>` / `--delete <id>` | Finish interrupted meetings; redo the after-call steps; trash a meeting |
| `--transcribe - [--speakers] < audio` / `--summarize < meeting.json` | Transcript or notes |
| `--calendar [url]` | Which invite a call would match |
| `--render [id] > page.png` | A meeting page as an image |
| `--mic-probe <s> [--vp]` | Mic device and loudness once a second |
| `--network-selftest` | Must report both targets blocked |

## Testing

- Done means `./build.sh test` passes, and, for behavior the gate can't see, the live test that covers it passed on the installed app.
- `tests/e2e/` drives the real app as a user does; `fixtures/e2e.toml` holds its script, thresholds and lane defaults. `lanes.py` appends a scored row per run to `evals/e2e.jsonl`.
- DetectorChecks names each FR-1 offline line `FR-1: …`; `tests/conformance/test_fr_coverage.py` fails a `done` FR no test names.
- Test speech: the `speech` group installs Kokoro; put `kokoro-v1.0.int8.onnx` (sha256 `6e742170…06cb`) and `voices-v1.0.bin` (sha256 `bca610b8…bf7d`) from github.com/thewh1teagle/kokoro-onnx release `model-files-v1.0` in `.models/kokoro/`.
- WhatsApp with a far side: `lanes.py --lane whatsapp --whatsapp-link <link>` starts `tests/support/whatsapp_guest.ts`, a throwaway Chrome that joins as a web guest and speaks; approve it in WhatsApp.

## Releases

`./build.sh release minor|patch` (directive 17), from a clean `main` equal to `origin/main`: gate, bump `pyproject.toml`, commit, build twice ad-hoc and require byte-identical apps, verify, zip with its SHA-256, tag `v<x.y.z>`, push, publish the GitHub release. Releases are ad-hoc signed on purpose: a certificate signature embeds its signing time, so only ad-hoc builds reproduce. `--notes <file>` says which number moved and why (directive 14).

## Resources

| Need | Where |
|---|---|
| Swift | Xcode Command Line Tools; the version pinned in `pyproject.toml` |
| Calendar feed | `GOOGLE_CALENDAR_ICS_URL` in GCP Secret Manager (`djdk-inc`), read by the helper through the user's `gcloud` login. Never stored |
| Diarization code | FluidAudio v0.18.4 (`e0c6103b`), Apache-2.0. Update: copy the same subset from a new tag, re-apply the NOTICE changes |
| Diarization model | `FluidInference/speaker-diarization-coreml`, snapshot `1ed7a66`, CC-BY-4.0 |
| Notes model | macOS's on-device `SystemLanguageModel`: nothing bundled, no network |
