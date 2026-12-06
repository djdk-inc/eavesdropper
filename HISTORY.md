# History

Why Eavesdropper's behavior is the way it is, newest first. `PRODUCT.md` holds the feature requests; `README.md` the behavior.

## Zoom and Meet record by default again, sound only (2026-12-06)

- **David wants every call transcribed and summarized without thinking about it**, so Zoom and Meet record by default once more; Record Video stays off for them (sound, transcript and notes only), and switching Record Calls off still ignores a lane's calls (for an interview, say). Reverses "Zoom and Meet are off by default" below. `e2e.py` now tests both lanes with their switches at default: recorded, not filmed.

## Calls nobody spoke in aren't kept (2026-12-06)

- **An outgoing WhatsApp call is a "call" while it rings** (WhatsApp holds the mic and speakers), so one nobody answered was saved: 41 s, ringing on the call side, an empty transcript, and a Drive copy. Now a transcribed call with no speech goes to the Trash instead, and never to Drive. Start Listening is kept either way, and so is any meeting whose transcription failed.

## WhatsApp: your side in a helper process (2026-12-06)

- **During a WhatsApp call the mic is only readable through voice processing** (the built-in mic turns into a raw 3-channel array at -83 dB; voice processing gives -46 dB). Voice processing reconfigures the audio of its own process, which stopped the call tap there: 0.5 s of an 84 s call side. So a WhatsApp call's mic runs in a copy of Eavesdropper (`--mic-helper`), started before the tap and stopped with it; measured on a live call, both sides 13.5 s of 12 s requested plus start-up, mic -55 dB. The helper dies with its parent (checked with `kill -9`).
- **The test call is generated, not placed by hand.** `test/whatsapp_guest.mjs` joins a WhatsApp call link as a web guest from a throwaway Chrome profile whose fake mic plays the test speech; the host admits it.

## Zoom and Meet are off by default (2026-12-06)

- **Interviews happen on Zoom and Meet**, and David doesn't want a recording made by default to look like cheating. Both lanes start with Record Calls off and are switched on from the menu; WhatsApp stays on, with video. `e2e.py` proves it on a real call: the call is ignored while the lane is at its default, then recorded once `--lane <id> record on` switches it (and the switch is put back after).

## Every call finishes itself, into Google Drive (2026-12-06)

- **Nothing to remember.** After transcription the app summarizes on-device, mixes both sides into `audio.m4a` (the full audio for lanes that don't film), writes `notes.md` (notes then transcript), and copies the meeting to `My Drive/Eavesdropper/<Zoom|Meet|WhatsApp|Start Listening>/<id>/`. Recovery after a crash runs the same steps; `--finish` re-runs them.
- **Drive by its desktop folder, not its API.** The recorder keeps no network entitlement: it writes into `~/Library/CloudStorage/GoogleDrive-*/My Drive` (a read-write sandbox exception) and Drive for desktop uploads. A copy is written to `<id>.saving` and renamed when whole, so Drive never uploads half a meeting under its real name. Recordings stay local too.
- **Screen Recording is asked at launch** when any lane films (WhatsApp does by default), not when the first call starts.

## Permissions are Eavesdropper's, whoever runs it (2026-12-06)

- **Command-line modes re-launch disclaimed.** macOS charges Microphone, Screen Recording, System Audio Recording and Automation to the *responsible* process: for a binary started from a shell, the terminal or agent that started it. So `fr1-live-test.py` run from Terminal or Claude asked *them* for screen recording. Any `--mode` now re-spawns itself with `responsibility_spawnattrs_setdisclaim` (the call LLDB and Chromium use); the copy doing the work is responsible for itself, so prompts and grants name Eavesdropper. The first copy relays stdio, signals and exit status; the worker `kill -9`s itself when the relay dies, so a forced-quit test still stops the recording mid-write.
- **Scripts read meetings through the app.** `~/Library/Containers/com.djdk.eavesdropper` is guarded as Eavesdropper's data: listing it from Claude fails ("Operation not permitted"), from Terminal it prompts. `--meetings` lists ids and status; `--inspect` now carries `meeting.json`.

## FR-1: Zoom, Meet and WhatsApp lanes, with video (2026-12-06)

- **WhatsApp is detected by mic and speakers at once.** The WhatsApp app uses the mic alone to record a voice note and the speakers alone to play one; only a call uses both. Its bundle IDs are `net.whatsapp.WhatsApp` (native app) and `desktop.WhatsApp` (older Electron app), matched by prefix so helper processes count. WhatsApp Web in a browser can't make calls, so it isn't a route.
- **WhatsApp calls are not titled from whatever meeting is on.** Zoom and Meet fall back to an invite happening now; a WhatsApp call is usually unplanned, so it takes an invite only when the invite mentions WhatsApp.
- **Lanes are switches, stored in UserDefaults as `lane.<app>.record` / `lane.<app>.video`.** Defaults are code (`CallApp.defaultLane`): Zoom and Meet sound only, WhatsApp sound and video, as David asked. Turning Record Calls off makes the detector skip that lane, so a call in progress ends after the usual ~3 s.
- **Video is a separate file merged after the call.** The audio path (CAF on the wall clock) stays exactly as it was; ScreenCaptureKit writes picture only, as a fragmented `screen.mov` whose session starts at the audio's host-time origin. After transcription, `finishVideo` copies picture and both audio sides into `video.mov` without re-encoding, and deletes `screen.mov` only after the result reads back at full length. A crash keeps all but the last 10 s fragment, and recovery merges it on the next launch.
- **Only the call app's windows are filmed** (`SCContentFilter(display:including:)`), on the display showing most of them, so other apps never reach the video. Start Listening films the whole screen minus Eavesdropper. 15 fps HEVC, at most 1920 px wide, keeps an hour near 1 GB.
- **Landed before a Mac build.** The work was done in a Linux cloud session: the core logic and its checks were compiled and run there, but the recorder target (ScreenCaptureKit, AppKit) only compiles on macOS and no Mac folder was reachable. David authorized landing through the In Flight board; the first `./build.sh install` and live calls are the remaining check.
