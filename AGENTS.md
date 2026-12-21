# Agents

Product truth: `PRODUCT.md`. Why the code is the way it is: `HISTORY.md`. Every setting, pin and threshold: `pyproject.toml`.

## Invariant

The recorder (`src/swift/Eavesdropper`) is sandboxed with no network entitlement and no networking code except `--network-selftest`, which must fail. Network needs go in the calendar helper (`src/swift/EavesdropperCalendar`), which hands over invite metadata only, through `~/Library/Application Support/Eavesdropper Calendar/calendar.json`. `./build.sh verify` and `tests/test_repo.py` hold this.

## Layout

| Path | What |
|---|---|
| `src/swift/EavesdropperCore` | Pure logic: call detection, lanes, iCal matching, meeting store, notes text |
| `src/swift/Eavesdropper` | The recorder: capture, filming, transcription, diarization, menu bar, window |
| `src/swift/EavesdropperCalendar` | The networked calendar helper |
| `src/swift/fluidaudio.patch` | Our changes to upstream FluidAudio |
| `scripts/inputs.py` | Downloads pinned inputs (models, whisper framework, FluidAudio) into `~/Library/Caches/Eavesdropper`, by sha256 |
| `Makefile`, `Config/` | The build: modules, flags, bundle, signing; Info.plists and entitlements |
| `scripts/build.py`, `scripts/gate.py` | `./build.sh` (identity, verify, install, release), and the pre-push gate |
| `tests/test_repo.py`, `tests/swift/`, `tests/e2e/` | Repo checks, Core logic checks, live tests on the installed app |

## Rules

- A user-visible change updates `PRODUCT.md` in the same change.
- No comments in Swift, Python or TypeScript; the gate rejects them unless marked `exception: <reason>`. Reasons go in `HISTORY.md`.
- Python 3.14, pyright strict, Typer CLIs; TypeScript on Bun.
- Outside code and models are pinned by sha256 in `pyproject.toml` and downloaded at build; the app itself never fetches.
- Never sign installs ad-hoc or change bundle identifiers: macOS keys privacy grants on both.
- Meetings change only through `MeetingStore.update`.
- The version moves only through `./build.sh release minor|patch`. Never major.

## How to operate

```bash
./build.sh test            # the full gate
./build.sh checks          # Swift build + DetectorChecks
./build.sh                 # dist/Eavesdropper.app, signed with the local identity
./build.sh verify          # isolation checks on the built app
./build.sh install         # gate, build, verify, replace /Applications/Eavesdropper.app, launch
./build.sh release minor   # or patch
```

- Signing needs keychain trust settings the Claude sandbox hides: run `build`, `install` and `release` outside it.
- First builds need `huggingface.co`, `codeload.github.com` and `github.com` (the whisper framework); later builds run from the cache.
- The build is `make` on the Command Line Tools, not Xcode. `DEVELOPER_DIR` defaults to `/Library/Developer/CommandLineTools`, so the pinned Swift is the one that builds whatever `xcode-select` says.
- `git push` runs the gate (`.githooks/pre-push`). It never gets skipped; `main` moves only through `land`. Documents run nothing; `tests/e2e|support|fixtures` skip Swift; anything else runs everything, within `[tool.gate] full_seconds` (15 s), or `cold_seconds` while this worktree's clang module cache is empty.
- Debug builds are incremental per module, by file timestamps; a module with any changed file recompiles whole. Caches stay in the worktree; none are shared.

Live tests play sound and use the mic; some ask for a call. Kokoro voices download on first use.

```bash
uv run python tests/e2e/lanes.py --lane listen     # or zoom, meet, whatsapp; scores to evals/e2e.jsonl
uv run python tests/e2e/lanes.py --check newest    # judge a real call afterwards
uv run python tests/e2e/listen.py --rounds 3       # generated meetings through Start Listening
uv run python tests/e2e/fr1.py --whatsapp --meet   # every FR-1 acceptance line
```

The app binary's modes (`Eavesdropper.app/Contents/MacOS/Eavesdropper`): `--version`, `--probe`, `--meetings`, `--inspect <id|newest>`, `--control start|stop`, `--lane <lane> <record|video> <on|off|default>`, `--listen-for <s> [--video]`, `--recover`, `--finish <id>`, `--retranscribe <id>`, `--delete <id>`, `--transcribe <file|-> [--speakers] [--json] [--as <label>]`, `--summarize < meeting.json`, `--calendar [url] [--whatsapp]`, `--network-selftest`. Anything else starting `--` exits 2. The menu app runs each track's transcription as a child `--transcribe --json`, so Whisper, Metal and diarizer memory returns to the system when it exits.

## Releases

`./build.sh release minor|patch` runs from a clean `main` equal to `origin/main`: gate, bump, build signed with the local identity, verify, zip with SHA-256, tag, push, GitHub release. Builds are not byte-identical: nobody else verifies this app's checksum.
