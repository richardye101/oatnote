# Oatnote

Oatnote is a native macOS menu bar app for local meeting notes and transcripts. Everything runs on your Mac with no meeting bots, no cloud uploads, and plain Markdown files stored in a folder you choose.

## Features

- **Automatic meeting detection:** Watches macOS Core Audio to see when Zoom, Microsoft Teams, Slack, Discord, FaceTime, Webex, or browser calls turn on your microphone, then pops up a compact floating prompt so you can start recording in one click.
- **No-bot audio capture:** Records your microphone alongside macOS system audio using Core Audio process taps (no virtual audio driver and no full Screen Recording permission required).
- **On-device transcription:** Uses Apple's macOS 26 `SpeechAnalyzer` and `SpeechTranscriber` to transcribe both tracks locally with no time limit.
- **Local neural speaker recognition:** Runs Rev.ai's Reverb Diarization v1 and WeSpeaker ResNet152-LM locally through `sherpa-onnx` across both your microphone and system audio. Speakers are grouped into `Speaker 1`, `Speaker 2`, etc. Click any speaker badge to rename them and save their 256-dimensional voiceprint locally so future meetings recognize them automatically.
- **Floating recording bubble:** Shrinks into a small draggable pill showing a live waveform, elapsed time, and quick controls to pause, resume, stop, or jump to the main window. It hides automatically whenever the main Oatnote window is open and reappears when you close or minimize it.
- **Borderless Markdown notes:** Write notes while recording or afterward with live Markdown styling (`#` headings, `**bold**`, `*italic*`, `` `code` ``, lists, checklists, `Cmd+B` / `Cmd+I` / `Cmd+E`), a Write/Preview toggle with clickable checkboxes, and automatic saving.
- **Pause, resume, and append:** Pause and resume mid-call, or click **Resume** on any past note to keep recording into the same Markdown file.
- **Plain local storage:** Every meeting saves as a Markdown file with YAML frontmatter in `~/Documents/Oatnote/` (configurable in Settings). Sidebar rows support trackpad swipe right to toggle Unread/Read and swipe left to Delete.

## Requirements

- macOS 26.0 or newer on Apple Silicon (`arm64`)
- Xcode / Swift 6.2+ (for building from source)
- GitHub CLI (`gh`) for `./scripts/setup-deps.sh`

## Using Oatnote

1. Launch `Oatnote.app` and look for the oat sprig icon in your menu bar.
2. Open **Settings** from the menu bar icon to check permissions and pick your transcripts folder:
   - **Microphone:** Required to capture voices picked up by your Mac's mic.
   - **System Audio Recording:** Required to capture remote participants via Core Audio process taps. Without it, Oatnote falls back to microphone-only recording.
3. Start a recording in any of three ways:
   - Click **Record** on the floating prompt when a call app turns on your mic.
   - Click **New Recording** from the menu bar icon (or **Test Meeting Prompt** to try the floating prompt without joining a call).
   - Click the mic icon in the toolbar inside the main Oatnote window.
4. Click any speaker badge in a transcript to rename that speaker across the meeting and optionally save their voiceprint for future meetings.

### Where files are stored

- **Transcripts and notes:** `~/Documents/Oatnote/YYYY-MM-DD_HH-mm_<title>.md` (or your custom folder from Settings). Each file contains YAML frontmatter (`id`, `title`, `started_at`, `ended_at`, `duration_seconds`, `detected_app`, `unread`), a `## Notes` section, and a `## Transcript` section.
- **Remembered voiceprints:** `~/Documents/Oatnote/.voiceprints.json` (hidden in Finder unless you press `Cmd+Shift+.`, or click **Reveal file** in **Settings > Speaker recognition**). Stores speaker names and 256-float embeddings only, never raw audio.
- **Neural diarization models:** Bundled directly inside `Oatnote.app/Contents/Resources/Models/` in release builds (so downloaded releases run immediately with zero setup), with `~/Library/Application Support/Oatnote/Models/` used during local development and tests.

## Development

### 1. Download local binary dependencies and neural models

`Vendor/` and the ONNX models are excluded from git to keep the repository small. Run the setup script once after cloning:

```bash
./scripts/setup-deps.sh
```

This downloads from `k2-fsa/sherpa-onnx` GitHub Releases (no Hugging Face required):
- `Vendor/sherpa-onnx.xcframework` (`libsherpa-onnx-c-api.dylib` with ONNX Runtime statically linked)
- `sherpa-onnx-reverb-diarization-v1/model.onnx` into `~/Library/Application Support/Oatnote/Models/`
- `wespeaker_en_voxceleb_resnet152_LM.onnx` into `~/Library/Application Support/Oatnote/Models/`

### 2. Run tests

```bash
swift test
```

The test suite in `Tests/OatnoteCoreTests/OatnoteCoreTests.swift` covers Markdown round-tripping (including nested `##` headings inside notes), collision-safe file persistence, meeting app and URL matching, mic debounce and snooze heuristics, PCM resampling, voiceprint blending, and live neural embedding extraction with `SherpaNeuralDiarizer`.

### 3. Build and run the `.app` bundle

Because macOS privacy permissions (`NSMicrophoneUsageDescription`, `NSAudioCaptureUsageDescription`) require a signed `.app` bundle with an `Info.plist`, build and launch with the bundling script instead of `swift run`:

```bash
./scripts/build-app.sh release
open dist/Oatnote.app
```

Pass `debug` instead of `release` for faster incremental builds during development (`./scripts/build-app.sh debug`).

## Project layout

```text
Package.swift                       SwiftPM manifest (OatnoteCore + Oatnote + SherpaOnnxC)
Resources/AppIcon.icns              macOS app icon
scripts/
  setup-deps.sh                     Downloads sherpa-onnx xcframework and ONNX models
  build-app.sh                      Builds, bundles Info.plist + dylib + icon, and ad-hoc signs Oatnote.app
Sources/
  OatnoteCore/
    Audio/                          Mic capture, Core Audio process tap, RMS metering, PCM conversion
    Detection/                      Known call apps catalog and Core Audio mic activity detector
    Diarization/                    Sherpa-ONNX neural diarizer, Accelerate fallback, voiceprint store
    Models/                         MeetingRecord, TranscriptSegment, DetectedMeeting
    Storage/                        Markdown frontmatter serializer and parser
    Transcription/                  Apple SpeechAnalyzer wrapper and RecordingSession orchestrator
  Oatnote/
    DesignSystem/ZDS.swift          ZDS light/dark tokens and reusable buttons/badges
    FloatingPanel/                  Always-on-top prompt pill and draggable recording bubble
    Views/                          Main window, Markdown notes editor, native menu bar, Settings
    AppState.swift                  Central @Observable app state
    MainWindowController.swift      Standard macOS window controller with auto bubble hiding
    OatnoteApp.swift                App entry point, menu bar oat icon, graceful quit handler
Tests/OatnoteCoreTests/             Swift Testing unit test suite
```
