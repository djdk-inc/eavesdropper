# Eavesdropper

<img src="assets/icon.png" width="96" alt="Eavesdropper spy icon">

Menu bar app that notices when you're in a Zoom, Google Meet or WhatsApp call, records its sound (and, per lane, its video) from your Mac, and saves a transcript titled after the calendar invite. It never joins calls; it only listens and watches on this Mac. Audio, video and transcription stay on the Mac.

![The Transcripts window: meeting details, on-device summary, and speaker-labelled transcript](assets/transcripts-window.png)

## What it does

- **Detects calls**: every second it checks which apps macOS says are using the mic or speakers.
  - Zoom app: Zoom is using audio (it only does so in a meeting).
  - Meet or Zoom in a browser (Chrome, Arc, Edge, Brave, Safari): the browser is using audio and has a meeting tab open (`meet.google.com/abc-defg-hij`, `zoom.us/wc/<id>`).
  - WhatsApp app: WhatsApp is using the mic and the speakers at once (a voice or video call). A voice note, which uses only one of them, isn't a call.
  - Starts after ~4 s, ends ~3 s after audio stops.
- **Records**: your mic and the meeting app's sound (not music or notifications), written as uncompressed `mic.caf` / `call.caf`, which survive a crash or forced quit. They're compressed to `mic.m4a` / `call.m4a` after transcription. Both files stay on the wall clock: if macOS skips audio frames (its system-audio tap does), the gap is filled with silence, so your lines and theirs line up.
- **Lanes**: Zoom, Google Meet, WhatsApp and Start Listening are separate lanes, each with its own switches under menu bar spy → Lanes: **Record Calls** (off ignores that lane's calls) and **Record Video**. Out of the box every lane records, transcribes and summarizes: **Zoom and Meet record sound only** (switch Record Video on to film them), WhatsApp records sound and video, and Start Listening records sound only. Switch a lane's Record Calls off to ignore its calls (say, before an interview).
- **Films** calls whose lane has Record Video on, with ScreenCaptureKit at 15 fps, up to 1920 px wide (HEVC): only the call app's windows (the browser's, for Meet or Zoom in a browser), on the display showing most of them; for Start Listening, the whole screen except Eavesdropper. It's written as `screen.mov` in 10 s fragments, so a crash keeps all but the last few seconds. After the call it's put together with both sides of the sound into `video.mov` (one audio track for your mic, one for the call), lined up with the transcript.
- **Never loses a call**: quitting, updating or logging out mid-call saves the meeting, and the next launch finishes any interrupted recording or transcription.
- **Transcribes** on-device after the call (Apple SpeechTranscriber). Your mic is labeled `You`; the call's audio is split by voice into `Speaker 1`, `Speaker 2`, … (on-device speaker diarization). The diarizer code and model live in this repo (`Vendor/FluidAudio`, `Models/`), so nothing is fetched at build time or run time.
- **Titles** the meeting after its Google Calendar invite, matched by Meet code or Zoom meeting ID, falling back to an event happening now. Copies time, organizer, attendees, location, description and link. If the calendar can't be read, the title is the start time.
- **Start Listening** (menu bar spy → Start Listening, or ⌘L in the menu) records your mic and everything the Mac plays, from any app, until you click **Stop Listening**. It's then transcribed, speaker-labelled and saved like a detected call ("Manual recording – <time>"). Call detection pauses while it runs.
- **Summarizes** every meeting right after transcription: notes (summary, decisions, action items with owners, open questions) from macOS's built-in on-device language model (Apple Foundation Models), entirely on the Mac: about 7 s for a short meeting, about a minute for a long one, which is condensed in parts first. **Summarize Again** redoes it. Needs Apple Intelligence turned on.
- **Full audio and notes**: both sides are also mixed into one `audio.m4a`, and `notes.md` holds the notes then the whole transcript.
- **Saves to Google Drive** (when Drive for desktop is set up): each finished meeting is copied to `My Drive/Eavesdropper/<Zoom|Meet|WhatsApp|Start Listening>/<meeting>/` (notes.md, video.mov, audio.m4a, mic.m4a, call.m4a, meeting.json). The recorder only writes into Drive's folder on the Mac; the Drive app uploads it, so the recorder itself still has no network access.
- **Copy Transcript** button puts the whole transcript on the clipboard as `[mm:ss] Speaker: text` lines.
- **Shows** everything in the Transcripts window (menu bar spy icon → Show Transcripts; a dot by its hat means a call is being recorded), grouped by lane. A meeting with video has a video mark in the list and a **Play Video** button; **Show Files** opens its folder in Finder.

## How summaries stay on the Mac

Summaries use the language model built into macOS 26 (Apple Intelligence's on-device model, `SystemLanguageModel` in Apple's Foundation Models framework). Its weights are already on your Mac; Eavesdropper bundles nothing.

1. Clicking **Summarize** checks that the model is available, which needs Apple Intelligence turned on.
2. The transcript is split into ~6,000-character parts, because the model reads about 4,096 tokens at a time.
3. Each part is condensed into bullets, then a final request turns the bullets into notes: summary, decisions, action items with owners, open questions.
4. Empty sections are dropped, and the notes are saved with the meeting.

The model runs on the Mac's Apple Silicon in a macOS system process. Eavesdropper never uses the cloud variant (`PrivateCloudComputeLanguageModel`), and the recorder itself can't open a network connection (see below). To see it for yourself, turn Wi-Fi off and click Summarize.

## Privacy and isolation

- **The recorder can't use the network.** `Eavesdropper.app` runs in the macOS App Sandbox with no network entitlement, so audio and transcripts can't leave the Mac. `./verify.sh` checks both the entitlements and a live connection attempt.
- **Only calendar metadata uses the network.** A separate helper, `Eavesdropper Calendar.app` (inside the app bundle), fetches your Google Calendar through the private iCal address (`GOOGLE_CALENDAR_ICS_URL` in Secret Manager, read with your `gcloud` login). It hands the recorder invite metadata through a read-only file, and never receives meeting data.
- **Meetings stay in the app's container**: `~/Library/Containers/com.djdk.eavesdropper/Data/Recordings/Eavesdropper/<start> <app>/`, holding `meeting.json`, `mic.m4a`, `call.m4a` and, for filmed calls, `video.mov`.

## Build and install

Needs macOS 26+ and the Xcode Command Line Tools (Swift version pinned in `.swift-toolchain`).

```bash
./build.sh test      # logic checks
./build.sh           # hermetic build → dist/Eavesdropper.app (no network during the build)
./build.sh install   # test + build + verify, quit the running app, replace /Applications/Eavesdropper.app, launch
```

Every build is signed with the same local certificate, "DJDK Local Code Signing" (the first build creates it in your
login keychain; macOS asks for your password once to trust it). So macOS asks for Microphone, System Audio Recording,
browser control and (the first time a call is filmed) Screen Recording once, and the grants survive rebuilds. Allow all four.

Live test: `./live-test.py --rounds 3` drives the installed app through Start/Stop Listening (`Eavesdropper --control start|stop`) and plays generated meetings through the speakers. Each meeting is a random dialogue spoken by random human-sounding local voices (Kokoro, test-only; setup in [AGENTS.md](AGENTS.md)). The script checks that the recording is complete, the words were heard, speakers are labelled, and both sides line up. Last run on 0.4.2: 3/3 passed, 94–99% of words heard, sides within 0.12 s.

Releases: `./release.sh` (see [AGENTS.md](AGENTS.md)). Every release is reproducible: `./verify-reproducible.sh` rebuilds twice and checks the results are byte-identical.

## Known limits

- In a Meet or browser-Zoom call, sound from other tabs in that browser is recorded too (one audio process per browser).
- Meet's pre-join screen uses the mic, so recording starts there.
- Without headphones your mic also picks up the others, so their words can show up under `You`.
- Speaker labels are by voice, not name. Similar voices can be merged into one speaker: in live tests a male voice was always kept apart, but two or three female voices of the same accent were often labelled as one speaker.
- If diarization fails, the call's lines stay labeled `Others`.
- Notes come from a small on-device model: good for gist and action items, and it can still misattribute an owner.
- Firefox isn't supported (its tabs can't be read).
- WhatsApp calls are recorded from the WhatsApp app on this Mac. A call taken on the iPhone isn't: iOS lets no app record another app's call audio, and its screen recording mutes calls. Answer WhatsApp calls on the Mac to have them recorded.
- During a WhatsApp call macOS hands other apps a nearly silent raw mic, so Eavesdropper records your side through Apple voice processing, in a second copy of itself (voice processing in the recorder would stop the call side). It's echo-cancelled: sound the Mac plays itself isn't on your side.
- An outgoing WhatsApp call is recorded from the moment it rings, since WhatsApp holds the mic and speakers then; a call nobody answers, or any call with no speech, goes to the Trash once transcribed and isn't copied to Drive (Start Listening recordings are kept).
- A muted WhatsApp call can stop using the mic; if it stays muted for more than ~3 s the recording ends and a new one starts when you unmute.
- Video follows the display that showed most of the call's windows when the call started; moving the call window to another display mid-call leaves it out of the picture.
- With Meet or Zoom in a browser, every window of that browser on the filmed display is in the picture, not only the meeting tab.
- macOS shows its screen-recording indicator while a call is filmed, and periodically asks you to confirm Eavesdropper may keep recording the screen.

## Credits

- Speaker diarization code: trimmed from [FluidAudio](https://github.com/FluidInference/FluidAudio) v0.18.4 by Fluid Inference, Apache-2.0. See `Vendor/FluidAudio/NOTICE`.
- Speaker diarization model (`Models/speaker-diarization`): Core ML conversion by Fluid Inference of [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1), licensed CC-BY-4.0.
