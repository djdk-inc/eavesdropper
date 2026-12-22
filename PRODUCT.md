# Product

Every user-visible behavior. Change this file in the same change as the behavior.

## 1. Call detection

Every second, Eavesdropper asks macOS which apps use the mic or speakers.

- **Zoom app**: a call while Zoom uses audio.
- **Meet or Zoom in Chrome, Arc, Edge, Brave or Safari**: a call while the browser uses audio and has a meeting tab (`meet.google.com/abc-defg-hij`, `zoom.us/wc/<id>`). Idle browsers are never queried; a browser that isn't running is never launched.
- **WhatsApp app**: a call while it uses mic and speakers at once. A voice note uses one, so it isn't a call.
- A call starts after ~4 s of hits and ends ~3 s after audio stops. Firefox and WhatsApp Web aren't supported.

## 2. Lanes

The menu bar menu opens with the version (greyed out), then the status line. Menu bar icon → Lanes (Local, Zoom, Google Meet, WhatsApp): per lane, Record Calls and Record Video.

| Lane | Record Calls | Record Video |
|---|---|---|
| Zoom, Google Meet | on | off |
| WhatsApp | on | on |
| Local | on, when asked | off |

Every recorded lane is transcribed and summarized. Record Calls off ignores the lane (for Local, it records video only); off mid-call ends the recording ~3 s later. Only switches the user changed are stored (`lane.<app>.record|video`).

## 3. Recording

- Your mic is `mic.caf`; the meeting app's sound (not music or notifications) is `call.caf`. Skipped frames are written as silence, so both stay on the wall clock.
- Uncompressed while recording, so a crash loses nothing; compressed to `mic.m4a`, `call.m4a` after transcription.
- WhatsApp: your side goes through Apple voice processing in a helper copy of Eavesdropper, so it's echo-cancelled. Outgoing calls record from the first ring. Muted over ~3 s, the recording ends and a new one starts on unmute.

## 4. Filming

With Record Video on: ScreenCaptureKit, 15 fps, up to 1920 px wide, HEVC.

- Only the call app's windows (the browser's for web calls), on the display showing most of them at the start. Local films the whole screen except Eavesdropper.
- Written as `screen.mov` in 10 s fragments; a crash keeps all but the last. After the call, picture and both sides of sound merge into `video.mov`, one audio track per side.
- macOS shows its screen-recording indicator and periodically asks to confirm.

## 5. Transcripts and speakers

- Transcribed on-device after the call with Whisper (`large-v3-turbo`, bundled in the app, no network). Speech is cut at pauses and packed into windows of up to 28 s; each window's language is detected, then written in its own script: Hangul for Korean, Latin letters for English, including English words inside Korean sentences. Only Korean and English are expected (`EavesdropperWhisperLanguages` in `Config/Eavesdropper-Info.plist`); a window detected as anything else is decoded as English, until another language is added to that list. Speech that comes back with no text is decoded again on its own. Line times come from the model's own word alignment, so both sides line up within a fraction of a second. Sound-effect tags like *music* and lines repeated three or more times are dropped. On the GPU, a 10-minute call takes ~3 to 6 minutes per side, in a short-lived helper process that exits afterwards, so the menu bar app's memory stays near its idle size (~15 to 25 MB). Without the bundled model it falls back to Apple's SpeechTranscriber (English only). Your mic is `You`; the call is split by voice into `Speaker 1`, `Speaker 2`, … (on-device diarization), or stays `Others` if that fails.
- Labels are by voice, not name. Similar voices can merge: same-accent female voices often did in live tests. Without headphones, others' words can land under `You`.
- Words the model was unsure of (under 50% token probability, the weakest token of the word) get a dotted orange underline in the Transcripts window, so a garbled place name or a loop-like hallucination stands out. The flags are saved in `meeting.json`; `notes.md`, the Drive copy and Copy Transcript stay plain text.
- **Copy Transcript** copies `[mm:ss] Speaker: text` lines (`[h:mm:ss]` past an hour).

## 6. Titles from Google Calendar

- Titled after the invite matched by Meet code or Zoom ID (for a recurring invite, the occurrence on the call's day), else an event happening now (never all-day). The meeting copies its time, organizer, attendees, location, description and link.
- WhatsApp takes an invite only if it mentions WhatsApp, else "WhatsApp call – <time>". If the calendar can't be read, the title is the start time.

## 7. Start Recording

Menu → Start Recording (⌘L) records what the Local lane has on (Record Calls: your mic and everything the Mac plays; Record Video: the whole screen) until **Stop Recording**, pausing call detection. With both off it is disabled. Titled after an invite happening now, else "Manual recording – <time>", and finished like a call.

## 8. Notes

macOS's on-device model writes summary, decisions, action items with owners and open questions, in ~7 s for a short meeting, ~1 min for a long one. Long transcripts are condensed in ~6,000-character parts first. **Summarize Again** redoes them. Needs Apple Intelligence; a small model can misattribute an owner.

## 9. Finishing a meeting

Automatically: notes; `audio.m4a` (both sides mixed); `notes.md` (notes, then transcript); and, with Drive for desktop, a copy at `My Drive/Eavesdropper/<lane>/<meeting>/` (notes.md, video.mov, audio.m4a, mic.m4a, call.m4a, meeting.json), written as `<meeting>.saving` and renamed when whole. A call nobody spoke in goes to the Trash and never to Drive. A failed step is logged and the rest run.

## 10. Never losing a call

Quitting, updating or logging out mid-call saves the meeting; the next launch finishes any interrupted recording, transcription or merge.

## 11. Transcripts window

Menu → Show Recordings (a dot on the icon means recording). Meetings grouped by lane, newest first; each lane starts collapsed. A page shows details, a Summary and a Transcript section; with video, also **Play Video** and **Show Files**.

**Off by default** behind the `EavesdropperGloss` flag in `Config/Eavesdropper-Info.plist`: David found the glosses read as odd word-for-word transliterations (2026-12-21). With the flag off there is no Gloss menu and nothing is translated; unsure words still show their dotted underline. Set it to true and rebuild to bring it back. What it does when on: In a transcript that mixes Korean and English, the **Gloss** menu above it picks a target language (English by default, 한국어, or Off). Each word not in that language shows its meaning in small type above it, like furigana. Each line is translated whole with Apple's Translation framework, then Apple's on-device model says which part of that translation each content word stands for, so `비` is "raining" in a sentence about rain and not a bare dictionary entry. Grammar is not glossed: particles, endings, fillers and connectives get no gloss, and a gloss is one to four words in the form the sentence uses ("ate", not "eat"). A word is Korean if it contains Hangul and English if it is Latin letters, so `deadline은` counts as Korean. It runs after the page opens, a line or so every 3 to 5 seconds from the top (a 10-minute call takes several minutes the first time), with a progress line, and is saved on this Mac so each line is glossed once. Without both language packs installed (System Settings › General › Language & Region › Translation Languages) no glosses show and the page says so. Without the on-device model, glosses fall back to one word at a time, which loses the sentence.

## 12. Privacy and permissions

- The recorder never uses the network: App Sandbox, no network entitlement. The Drive copy goes to Drive's local folder.
- A separate helper (`Eavesdropper Calendar.app`, inside the bundle) reads the private iCal address from Secret Manager with your `gcloud` login and hands over invite metadata only.
- Meetings live in `~/Library/Containers/com.djdk.eavesdropper/Data/Recordings/Eavesdropper/<meeting>/`.
- Asked at launch, under Eavesdropper's own name: Microphone (your side), System Audio Recording (their side), Automation (reading browser tab URLs), Screen Recording (filming).

## 13. Known gaps

- Web calls also record the browser's other tabs, and film every window of that browser on the display.
- Meet's pre-join screen uses the mic, so recording starts there.
- WhatsApp calls answered on the iPhone aren't recorded.
- Moving the call window to another display mid-call drops it from the picture.

## Feature requests

Agents take the lowest `proposed` FR, set it `in progress`, build it with a `FR-N: <line>` check per acceptance line (offline in DetectorChecks, live in `tests/e2e/`), then set it `done` with reasons in `HISTORY.md`.

### FR-1: Zoom, Meet and WhatsApp lanes, with video

- **Outcome:** Zoom, Meet and WhatsApp calls record automatically, each lane with its own record and film switches, keeping sound and picture.
- **Why:** David has WhatsApp voice and video calls as well as Zoom and Meet, and wants them captured with no button to press.
- **Acceptance:**
  - A WhatsApp call in the Mac app (mic and speakers in use at once) is detected and recorded like a Zoom or Meet call; a voice note, which uses only one of them, is not.
  - Each lane (Local, Zoom, Google Meet, WhatsApp) has its own switches in the menu bar menu: Record Calls and Record Video. Turning a lane's Record Calls off stops its calls being recorded.
  - Defaults: every lane records, transcribes and summarizes. Zoom and Meet record sound only (Record Video off); WhatsApp records sound and video (video on); Local records sound only.
  - With video on, the call app's windows (the browser's for Meet or browser Zoom; the whole screen for Local, minus Eavesdropper) are filmed with ScreenCaptureKit while the call lasts.
  - After the call the meeting folder holds `video.mov`: the picture with both sides of the sound (your mic and the call), lined up; plus `mic.m4a` and `call.m4a` as before.
  - A crash or forced quit mid-call keeps the video up to the last 10 s fragment, and the next launch still merges it.
  - The Transcripts window lists meetings grouped by lane, and a meeting with video has Play Video and Show Files buttons.
  - A WhatsApp call takes its title from a calendar invite only when the invite mentions WhatsApp; otherwise "WhatsApp call – <time>".
- **Status:** done: offline checks pass, and David's real WhatsApp calls (2026-12-13, 2026-12-20) recorded with both sides of sound and `video.mov`. `tests/e2e/fr1.py` was not run.
- **Source:** David, 2026-12-06.

### FR-2: Transcribe Korean and English mixed in one call

- **Outcome:** A call where David switches between Korean and English, even mid-sentence, is transcribed in the language of each part: Hangul for Korean, Latin letters for English.
- **Why:** The 2026-12-20 WhatsApp call came out as garbled English, so the transcript and summary were useless.
- **Acceptance:**
  - Each speech segment gets its own detected language, so an English sentence in a Korean call is not dropped.
  - English words inside a Korean sentence stay in Latin letters, not Hangul phonetics.
  - Korean words are written in Hangul, never romanized.
  - A Korean-only or English-only call transcribes as well as today.
  - Everything runs on this Mac with pinned, downloaded models; the recorder keeps no network entitlement.
  - Lines whose words the model is unsure of are flagged in the transcript.
- **Status:** done: Whisper `large-v3-turbo` is bundled and decodes per-window language (`cbb4ec8`); unsure words are saved per line and underlined in the Transcripts window; offline checks pass. David's real WhatsApp calls (2026-12-13, 2026-12-20) re-transcribe to Hangul. Those calls are nearly all Korean, so mixing inside a sentence was only checked on synthetic speech, where English words outside the prompt's style can still be lost.
- **Source:** David, 2026-12-20.

### FR-3: Gloss the non-target language in mixed transcripts

- **Outcome:** In a transcript that mixes languages (Korean and English first), each word outside the target language shows its translation in the target language above it, like furigana.
- **Why:** David speaks Korean and English in one sentence and wants to read a call in one language without losing the original words.
- **Acceptance:**
  - The target language defaults to English; Korean is selectable.
  - Words not in the target language carry a small gloss above them in the Transcripts window.
  - A word that cannot be translated on this Mac (no language pack) shows no gloss.
  - Translation runs on this Mac only, with Apple's Translation framework, and Apple's on-device model maps each word to its meaning in its sentence.
  - `notes.md`, the Drive copy and Copy Transcript stay plain text.
- **Status:** done: the gloss rows are built and the logic checks pass. Translation was run on this Mac under the recorder's sandbox entitlements, and the Transcripts rows were rendered offscreen with real sentence-level glosses. David's first look at the window found most words unglossed (the first version published nothing until every word was translated); that is fixed, and the window itself has not been re-checked on screen.
- **Source:** David, 2026-12-20.
