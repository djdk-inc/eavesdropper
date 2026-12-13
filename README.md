<h1 align="center"><img src="assets/icon.png" width="64" alt=""><br>Eavesdropper</h1>

<p align="center">A Mac menu bar app that records, transcribes and summarizes your Zoom, Meet and WhatsApp calls, entirely on your Mac.</p>

## Build and install

Needs macOS 26 on Apple Silicon, Apple Intelligence for notes, the Xcode Command Line Tools and [uv](https://docs.astral.sh/uv/).

1. Run `./build.sh install`. The first build downloads the pinned diarizer code and model, and creates a local signing certificate (macOS asks for your password once).
2. Allow the permissions it asks for at launch: Microphone, System Audio Recording, browser Automation, Screen Recording.
3. For calendar titles, run `gcloud auth login`.

## Use

- Join a call: the menu bar icon gets a dot while it records. When the call ends, the meeting is transcribed, summarized and copied to Google Drive.
- **Show Recordings** lists every meeting. **Lanes** turns recording and filming on or off per app. **Start Recording** records anything the Mac plays, as the Local lane is set.
- The recorder has no network access; only the calendar helper goes online, for invite titles.

Behavior: [PRODUCT.md](PRODUCT.md). Building and testing: [AGENTS.md](AGENTS.md). Credits: diarization by [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0) and Fluid Inference's Core ML conversion of [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) (CC-BY-4.0).
