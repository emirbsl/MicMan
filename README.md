# Mic Man (v1.5.0)

A fully offline, on-device macOS audio recording, meeting capture, and AI transcription application built for **Apple Silicon** Macs using **Swift**, **AppKit**, **CoreAudio Process Tap**, **ScreenCaptureKit**, and statically linked **`whisper.cpp`** with Metal GPU acceleration.

---

## Key Features

- **100% Local & Offline Transcription:** No internet connection, API keys, or cloud accounts required. `whisper.cpp` is compiled statically with `WHISPER_CURL=OFF` and Metal acceleration (`GGML_METAL=ON`), ensuring recordings never leave your Mac.
- **Three Capture Modes:**
  - **Microphone:** Live voice recording from the active input device.
  - **System Audio:** Captures system/app audio (including FaceTime and meetings) via macOS 14.2+ **CoreAudio Process Tap** / **ScreenCaptureKit**.
  - **Meeting Mode (Microphone + System):** Records both channels separately and merges the transcript chronologically with speaker labels (`Ben` / `Karşı Taraf`).
- **Built-In Recording Library & Waveform Sidebar:** Automatically persists recordings, dual speaker tracks, transcripts, and mini waveforms under `~/Library/Application Support/MicMan/Kutuphane/`.
- **Click-to-Seek & Synchronized Playback:** Click any word or `[mm:ss]` timestamp to jump straight to that moment in the audio. Supports auto-follow scrolling, full-text search (`⌘F`), and real amplitude waveforms extracted with `AVAssetReader`.
- **Resilient Audio Pipeline:** Converts audio read-only into bounded 5-minute 16 kHz mono PCM WAV chunks with 2-second overlap, skips silent chunks, filters common Whisper hallucinations, and supports clean job cancellation (`TaskControl`).

---

## Project Structure

```text
MicMan/
├── Sources/
│   ├── main.swift                  # Application entry point
│   ├── AppDelegate.swift           # Main window, playback, library sidebar & UI coordination
│   ├── AudioCaptureManager.swift   # Microphone, CoreAudio Process Tap & ScreenCaptureKit capture
│   ├── TranscriptionEngine.swift   # PCM chunking, whisper-cli subprocess runner & speaker merge
│   ├── WaveformExtractor.swift     # Audio amplitude waveform extraction via AVAssetReader
│   ├── LibraryStore.swift          # Local JSON-indexed recording & transcript persistence
│   ├── CustomControls.swift        # Custom AppKit UI controls & interactive waveform view
│   ├── Models.swift                # Core transcript and recording data models
│   └── Theme.swift                 # Color palette and typography definitions
├── Scripts/generate_icon.swift     # AppIcon generator script
├── Resources/                      # AppIcon.icns and source assets
├── vendor/whisper.cpp/             # Vendored whisper.cpp source (compiled statically)
├── Info.plist                      # Bundle metadata & macOS privacy usage descriptions
└── build.sh                        # End-to-end build, SHA-256 model check & ad-hoc codesign
```

---

## Tech Stack

- **Language:** Swift 5, C/C++ (`whisper.cpp` / `ggml`), Zsh
- **macOS Frameworks:** AppKit / Cocoa, AVFoundation, CoreAudio (Process Tap), ScreenCaptureKit, CoreMedia
- **AI Inference:** Local Whisper (`ggml-small-q5_1.bin`) accelerated with Apple Metal GPU
- **Build System:** CMake, `swiftc`, `codesign`

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘R` | Start / stop live recording |
| `⌘O` | Import an audio file (M4A, MP3, WAV) |
| `⌘↩` | Transcribe |
| `Space` | Play / pause (playback mode) |
| `←` / `→` | Seek 5 seconds backward / forward |
| `⌘F` | Search inside transcript |
| `⌘⇧C` | Copy full transcript |
| `⌘S` | Export transcript as UTF-8 `.txt` |

---

## Prerequisites & Build

### Requirements
- **Apple Silicon Mac** (`arm64`), **macOS 13.0+** (**macOS 14.2+** recommended for CoreAudio Process Tap system audio capture)
- Xcode Command Line Tools (`swiftc`, `codesign`)
- `cmake` (e.g., `brew install cmake`)

### Setup & Compile

1. Clone the repository:
   ```zsh
   git clone https://github.com/emirbsl/MicMan.git
   cd MicMan
   ```

2. Download the quantized Whisper model (`ggml-small-q5_1.bin`, ~190 MB — excluded from Git) and place it at `Model/ggml-small-q5_1.bin`. The build script verifies its SHA-256 checksum automatically:
   ```text
   ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb
   ```

3. Build the macOS `.app` bundle:
   ```zsh
   chmod +x build.sh
   ./build.sh          # Incremental build -> produces "Mic Man.app"
   ./build.sh --clean  # Clean rebuild including whisper.cpp
   ```

4. Launch the app:
   ```zsh
   open "Mic Man.app"
   ```

---

## Licenses

- Application code: [MIT License](LICENSE)
- Whisper model: [MODEL-LICENSE.txt](MODEL-LICENSE.txt)
- `whisper.cpp`: [vendor/whisper.cpp/LICENSE](vendor/whisper.cpp/LICENSE)
