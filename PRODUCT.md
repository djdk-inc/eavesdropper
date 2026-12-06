# Eavesdropper: product features

Every user-visible behavior of Eavesdropper lives in `README.md`; this file is the queue of feature requests. Update both in the same change that changes a behavior.

## Feature requests

The owner publishes feature requests here and sticks an agent on them.

### Format

Copy this block for each request. Give it the next free number.

```md
### FR-000: <short title>

- **Outcome:** <the user-visible result, in one sentence>
- **Why:** <the problem it solves, with the evidence or report that raised it>
- **Acceptance:**
  - <checkable condition 1>
  - <checkable condition 2>
- **Status:** proposed | in progress | done | dropped
- **Source:** <link or pointer to the originating report, issue, or conversation>
```

### Agent pickup instructions

1. Read this file, `AGENTS.md` and `README.md` first.
2. Take the lowest-numbered request with status `proposed`, unless the owner names one.
3. Set its status to `in progress` in the same change that starts the work.
4. Build it end to end: a `DetectorChecks` check per acceptance line that can run offline, named `FR-N: <line>` or carrying the line's words, failing before and passing after; the live lines checked on the Mac with the built app.
5. On completion set the status to `done`. A request you cannot finish stays `in progress` with one line under it saying what blocks it.

### Queue

### FR-1: Zoom, Meet and WhatsApp lanes, with video

- **Outcome:** Eavesdropper records Zoom, Google Meet and WhatsApp calls automatically, each in its own lane with its own switches for recording the call and filming it, and keeps the call's sound and picture, not only its transcript.
- **Why:** David has WhatsApp voice and video calls as well as Zoom and Meet, and wants their audio and video captured automatically on the Mac, with no button to press (David, 2026-12-06).
- **Acceptance:**
  - A WhatsApp call in the Mac app (mic and speakers in use at once) is detected and recorded like a Zoom or Meet call; a voice note, which uses only one of them, is not.
  - Each lane (Zoom, Google Meet, WhatsApp, Start Listening) has its own switches in the menu bar menu: Record Calls and Record Video. Turning a lane's Record Calls off stops its calls being recorded.
  - Defaults: Zoom and Meet are off (not recorded until their Record Calls is switched on; interviews happen there and recording one by default could pass for cheating), and record sound only once on; WhatsApp records sound and video (video on); Start Listening records sound only.
  - With video on, the call app's windows (the browser's for Meet or browser Zoom; the whole screen for Start Listening, minus Eavesdropper) are filmed with ScreenCaptureKit while the call lasts.
  - After the call the meeting folder holds `video.mov`: the picture with both sides of the sound (your mic and the call), lined up; plus `mic.m4a` and `call.m4a` as before.
  - A crash or forced quit mid-call keeps the video up to the last 10 s fragment, and the next launch still merges it.
  - The Transcripts window lists meetings grouped by lane, and a meeting with video has Play Video and Show Files buttons.
  - A WhatsApp call takes its title from a calendar invite only when the invite mentions WhatsApp; otherwise "WhatsApp call – <time>".
- **Status:** in progress: landed on main and the offline checks pass; the live lines (and the first macOS compile of the recorder) wait on a Mac build (`./build.sh install`, allow Screen Recording, then `./fr1-live-test.py --whatsapp --meet`, which checks every line by name and ends `FR-1 LIVE: PASS n/n`; look at the Transcripts window and rerun with `--window-ok`).
- **Source:** David, 2026-12-06, this session ("Eavesdropper").
