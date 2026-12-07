# Eavesdropper: product features

Every user-visible behavior of Eavesdropper. Update this file in the same change that changes a behavior.

## 1. Call detection

Every second, Eavesdropper asks macOS which apps are using the mic or the speakers.

- **Zoom app**: a call while Zoom uses audio (it only does so in a meeting).
- **Meet or Zoom in a browser** (Chrome, Arc, Edge, Brave, Safari): a call while the browser uses audio and has a meeting tab open (`meet.google.com/abc-defg-hij`, `zoom.us/wc/<id>`). Idle browsers are never queried, and a browser that isn't running is never launched.
- **WhatsApp app**: a call while WhatsApp uses the mic and the speakers at once. A voice note uses only one, so it isn't a call.
- A call starts after ~4 s of hits and ends ~3 s after audio stops.
- Firefox isn't supported (its tabs can't be read). WhatsApp Web can't make calls, so it isn't a route.

## 2. Lanes

Zoom, Google Meet, WhatsApp and Start Listening are separate lanes, each with two switches under menu bar spy → Lanes.

| Lane | Record Calls | Record Video |
|---|---|---|
| Zoom | on | off |
| Google Meet | on | off |
| WhatsApp | on | on |
| Start Listening | always (when asked) | off |

- Every lane that records also transcribes and summarizes.
- Record Calls off ignores that lane's calls; switching it off mid-call ends the recording ~3 s later.
- Only switches the user changed are stored (`lane.<app>.record`, `lane.<app>.video`); the rest follow the default.

## 3. Recording

- Both sides are recorded: your mic as `mic.caf`, and the meeting app's sound (not music or notifications) as `call.caf`.
- Both files stay on the wall clock: frames macOS skips are written as silence, so your lines and theirs line up.
- Recordings are uncompressed CAF while recording, so a crash or forced quit loses nothing; they're compressed to `mic.m4a` / `call.m4a` after transcription.
- During a WhatsApp call your side is recorded through Apple voice processing, in a helper copy of Eavesdropper, so it's echo-cancelled: sound the Mac plays itself isn't on your side.
- A muted WhatsApp call can stop using the mic; muted for more than ~3 s, the recording ends and a new one starts on unmute.
- An outgoing WhatsApp call is recorded from the moment it rings.

## 4. Filming

Calls in a lane with Record Video on are filmed with ScreenCaptureKit at 15 fps, up to 1920 px wide (HEVC).

- Only the call app's windows are filmed (the browser's, for Meet or Zoom in a browser), on the display showing most of them when the call starts. Start Listening films the whole screen except Eavesdropper.
- The picture is written as `screen.mov` in 10 s fragments; a crash keeps all but the last fragment.
- After the call, picture and both sides of the sound are merged into `video.mov` (one audio track per side), lined up with the transcript.
- macOS shows its screen-recording indicator while filming, and periodically asks to confirm Eavesdropper may keep recording the screen.

## 5. Transcripts and speakers

- Transcribed on-device after the call (Apple SpeechTranscriber).
- Your mic is labeled `You`; the call is split by voice into `Speaker 1`, `Speaker 2`, … (on-device diarization). If diarization fails, the call's lines stay `Others`.
- Labels are by voice, not name. Similar voices can merge: in live tests a male voice was always kept apart, but two or three female voices of the same accent were often one speaker.
- Without headphones the mic also hears the others, so their words can appear under `You`.
- **Copy Transcript** puts the transcript on the clipboard as `[mm:ss] Speaker: text` lines.

## 6. Titles from Google Calendar

- A meeting is titled after its invite, matched by Meet code or Zoom meeting ID (recurring series included), else by an event happening now (never an all-day one).
- A WhatsApp call takes an invite only when the invite mentions WhatsApp; otherwise "WhatsApp call – <time>".
- The meeting copies the invite's time, organizer, attendees, location, description and link.
- If the calendar can't be read, the title is the start time.

## 7. Start Listening

Menu bar spy → Start Listening (⌘L in the menu) records your mic and everything the Mac plays, from any app, until **Stop Listening**. Call detection pauses meanwhile. The recording is saved as "Manual recording – <time>" and finished like a call.

## 8. Notes

- Right after transcription, macOS's on-device model (Apple Foundation Models) writes notes: summary, decisions, action items with owners, open questions. About 7 s for a short meeting, about a minute for a long one.
- Long transcripts are condensed in ~6,000-character parts first; empty sections are dropped.
- **Summarize Again** redoes the notes. Needs Apple Intelligence on.
- Notes come from a small model: good for gist and action items, and it can misattribute an owner.

## 9. Finishing a meeting

Every finished meeting, with nobody asking:

1. Notes (section 8).
2. `audio.m4a`: both sides mixed into one file.
3. `notes.md`: the notes, then the whole transcript.
4. A copy in Google Drive (when Drive for desktop is set up): `My Drive/Eavesdropper/<Zoom|Meet|WhatsApp|Start Listening>/<meeting>/` with notes.md, video.mov, audio.m4a, mic.m4a, call.m4a, meeting.json. It's written as `<meeting>.saving` and renamed when whole.

- A call nobody spoke in (one that rang unanswered) goes to the Trash once transcribed and is never copied to Drive. Start Listening recordings and failed transcriptions are kept.
- Each step that fails is logged and the rest still run.

## 10. Never losing a call

Quitting, updating or logging out mid-call saves the meeting; the next launch finishes any interrupted recording, transcription or video merge.

## 11. Transcripts window

Menu bar spy → Show Transcripts; a dot by the spy's hat means a call is being recorded.

- Meetings are grouped by lane, newest first.
- A meeting with video has a video mark, **Play Video** and **Show Files** (opens its folder in Finder).
- A meeting page shows its details, notes and speaker-labeled transcript.

## 12. Privacy and permissions

- **The recorder never uses the network.** It runs in the App Sandbox with no network entitlement, so audio, video and transcripts can't leave the Mac (the Drive copy is written to Drive's local folder; the Drive app uploads it).
- **Only calendar metadata uses the network**, through a separate helper (`Eavesdropper Calendar.app`, inside the app bundle). It reads the private iCal address from Secret Manager with your `gcloud` login, and hands the recorder invite metadata through a read-only file. It never receives meeting data.
- Meetings live in the app's container: `~/Library/Containers/com.djdk.eavesdropper/Data/Recordings/Eavesdropper/<meeting>/`.
- Permissions, all requested at launch and listed under Eavesdropper's own name:
  - Microphone: your side of the call.
  - System Audio Recording: the call's side.
  - Automation (browsers): reading tab URLs to tell a Meet or Zoom tab from other browser audio.
  - Screen Recording: filming, when any lane has Record Video on.

## 13. Known gaps

- In a Meet or browser-Zoom call, sound from other tabs in that browser is recorded too (one audio process per browser), and every window of that browser on the filmed display is in the picture.
- Meet's pre-join screen uses the mic, so recording starts there.
- A WhatsApp call taken on the iPhone isn't recorded: iOS lets no app record another app's call audio. Answer on the Mac.
- Moving the call window to another display mid-call leaves it out of the picture.

---

## Feature requests

The owner publishes feature requests here and sticks an agent on them. `HISTORY.md` is where finished work explains itself.

### Format

```md
### FR-NNN: <short title>

- **Outcome:** <the user-visible result, in one sentence>
- **Why:** <the problem it solves, with the evidence or report that raised it>
- **Acceptance:**
  - <checkable condition 1>
- **Status:** proposed | in progress | done | dropped
- **Source:** <pointer to the originating report or conversation>
```

### Agent pickup instructions

1. Read this file, `AGENTS.md` and `HISTORY.md` first.
2. Take the lowest-numbered `proposed` request, unless the owner names one; set it `in progress` in the change that starts the work.
3. Build it end to end: a `DetectorChecks` check per acceptance line that can run offline, named `FR-N: <line>`; the live lines checked by an e2e test in `tests/e2e/` on the installed app; the numbered section above updated.
4. On completion set it `done` and put the reasoning in `HISTORY.md`. A request you cannot finish stays `in progress` with one line saying what blocks it.

### Queue

### FR-1: Zoom, Meet and WhatsApp lanes, with video

- **Outcome:** Eavesdropper records Zoom, Google Meet and WhatsApp calls automatically, each in its own lane with its own switches for recording the call and filming it, and keeps the call's sound and picture, not only its transcript.
- **Why:** David has WhatsApp voice and video calls as well as Zoom and Meet, and wants their audio and video captured on the Mac with no button to press.
- **Acceptance:**
  - A WhatsApp call in the Mac app (mic and speakers in use at once) is detected and recorded like a Zoom or Meet call; a voice note, which uses only one of them, is not.
  - Each lane (Zoom, Google Meet, WhatsApp, Start Listening) has its own switches in the menu bar menu: Record Calls and Record Video. Turning a lane's Record Calls off stops its calls being recorded.
  - Defaults: every lane records, transcribes and summarizes. Zoom and Meet record sound only (Record Video off); WhatsApp records sound and video (video on); Start Listening records sound only.
  - With video on, the call app's windows (the browser's for Meet or browser Zoom; the whole screen for Start Listening, minus Eavesdropper) are filmed with ScreenCaptureKit while the call lasts.
  - After the call the meeting folder holds `video.mov`: the picture with both sides of the sound (your mic and the call), lined up; plus `mic.m4a` and `call.m4a` as before.
  - A crash or forced quit mid-call keeps the video up to the last 10 s fragment, and the next launch still merges it.
  - The Transcripts window lists meetings grouped by lane, and a meeting with video has Play Video and Show Files buttons.
  - A WhatsApp call takes its title from a calendar invite only when the invite mentions WhatsApp; otherwise "WhatsApp call – <time>".
- **Status:** in progress: offline checks pass; the live lines wait on `uv run python tests/e2e/fr1.py --whatsapp --meet --window-ok` against the installed app.
- **Source:** David, 2026-12-06.
