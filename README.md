<h1 align="center"><img src="assets/icon.png" width="64" alt=""><br>Eavesdropper</h1>

<p align="center">A Mac menu bar app that records, transcribes and summarizes your Zoom, Meet and WhatsApp calls, entirely on your Mac.</p>

![The Transcripts window: meeting details, on-device notes, and a speaker-labeled transcript](assets/transcripts-window.png)

## Install

Needs macOS 26 or later on Apple Silicon, with Apple Intelligence on for notes.

1. Install the Xcode Command Line Tools (`xcode-select --install`) and [uv](https://docs.astral.sh/uv/).
2. Clone this repo and run `./build.sh install`. The first run creates a local code-signing certificate; macOS asks for your password once to trust it.
3. Allow the four permissions Eavesdropper asks for at launch: Microphone, System Audio Recording, browser Automation and Screen Recording.
4. For calendar titles, sign in with `gcloud auth login` (the helper reads your private iCal address from Secret Manager).

## Use

- Join a call. The spy in the menu bar gets a dot while Eavesdropper records it; when the call ends, it transcribes, writes notes and copies the meeting to Google Drive.
- **Show Transcripts** opens every meeting, grouped by Zoom, Meet, WhatsApp and Start Listening.
- **Lanes** turns recording and filming on or off per app.
- **Start Listening** records anything the Mac plays, from any app, until you stop it.

Nothing leaves your Mac but calendar lookups: the recorder has no network access at all.

## More

- [PRODUCT.md](PRODUCT.md): every feature, default and limit, and the feature-request queue.
- [AGENTS.md](AGENTS.md): building, testing and releasing.
- [HISTORY.md](HISTORY.md): why the code is the way it is.
- Credits: speaker diarization code from [FluidAudio](https://github.com/FluidInference/FluidAudio) v0.18.4 (Apache-2.0, `src/swift/Vendor/FluidAudio/NOTICE`); its model is Fluid Inference's Core ML conversion of [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) (CC-BY-4.0).
