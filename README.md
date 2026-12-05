# OpenMic — iOS prototype

All-day conversation capture → on-device transcription → speaker labels → summaries → "Ask your day".

> Status: prototype for personal testing. It was written without a Mac, so it has **not been compiled yet**. Expect a few small fixes on the first build in Xcode 27.

## Requirements
- Xcode 27, iOS 27 SDK. Deployment target: iOS 27.0
- iPhone 15 Pro or newer, including iPhone Duo. Needs Apple Intelligence for summaries
- A real device. The Simulator has no all-day mic, so use **Today › ••• › Load sample day** to see the UI

## Open & run
1. Open `OpenMic.xcodeproj`. Alternatively, run `xcodegen` with `project.yml`.
2. Under Signing & Capabilities, choose your team and change the bundle ID if needed.
3. **Recommended:** go to File › Add Package Dependencies… and add `https://github.com/FluidInference/FluidAudio.git` (product `FluidAudio`). This turns on speaker diarization. Without it, the app builds with unlabeled speakers.
4. Optional: request Apple's managed **Private Cloud Compute** entitlement (developer.apple.com/private-cloud-compute). Then choose *Settings › Summaries & answers › Private Cloud Compute*. Until you have it, the app falls back to on-device automatically.
5. Run on your iPhone, tap the mic, then lock the phone. The orange indicator confirms that it's still listening.

## Architecture
```
Mic ─▶ AudioCaptureEngine (AVAudioEngine, 16 kHz mono)
        └▶ VoiceActivityDetector (energy + adaptive floor) ── silence is never stored
             └▶ AAC clips (24 kbps, file-protected, excluded from backup)
                  └▶ AppleSpeechTranscriptionService (SpeechAnalyzer/SpeechTranscriber, on device)
                       └▶ SpeakerDiarizer (FluidAudio / pyannote Core ML, on device) → "Me", "Maya", "Speaker 2"
                            └▶ Summarizer (Foundation Models, guided generation → title, summary, key points,
                               action items WITH owner, topics) — on device or Private Cloud Compute
                                 └▶ Chunker + AppleSentenceEmbedding → MemoryChunk (SwiftData)
                                      └▶ RecallEngine (hybrid semantic + keyword retrieval → cited answer)
```
- **Live mode:** each conversation is processed about 2 minutes after it ends. **Battery saver:** processing waits for a `BGProcessingTask` that runs only while the phone is charging.
- Audio is deleted after diarization unless *Keep audio recordings* is on.
- Each provider sits behind a protocol (`TranscriptionProviding`, `SpeakerDiarizing`, `EmbeddingProviding`, `ModelFactory`), so a cloud option can be added without touching the UI.

## Folder map
| Folder | What |
|---|---|
| `App/` | App entry, data container, background task registration |
| `Capture/` | Mic engine, voice activity detection, interruption handling |
| `Transcription/` | SpeechAnalyzer transcription, speaker diarization |
| `Intelligence/` | Summaries, embeddings, recall (RAG) |
| `Pipeline/` | `RecordingCoordinator`, which orchestrates everything |
| `Models/` | SwiftData models |
| `Location/` | Low-power location tagging + place names |
| `Diagnostics/` | Battery test logger (15-min samples, interruptions, CSV export) |
| `Views/` | SwiftUI with Liquid Glass (tab bar + search tab, bottom accessory, glass controls, sidebar/split view on iPhone Duo) |

## Places (conversation locations)
- Turn it on in Settings › Location. iOS asks for "While Using" first; choose **Always** so conversations get tagged while the phone is locked.
- Low power: visit monitoring and significant-change updates, plus a single ~100 m fix only when a conversation starts and the cached location is over 15 minutes old. There's no continuous GPS and no `location` background mode.
- Place names come from MapKit `MKReverseGeocodingRequest` (iOS 26+) and are cached per ~100 m.
- The **Places** tab is a map with one pin per place showing a count. Tap a pin to list the conversations held there.
- Ask understands places, e.g. "What did we discuss at the office last week?"
- Coordinates and names stay in on-device SwiftData. The battery test logs the location mode and the number of fixes.

## Phase 0 battery test
1. Go to Settings › Battery test results and tap **Start a battery test**.
2. Unplug, start listening, and use the phone normally for about 12 hours.
3. Every 15 minutes it logs battery %, charging state, listening uptime, thermal state and Low Power Mode. It also records each interruption and how it ended: a call, Siri, another app, a mic change, or iOS closing the app.
4. The results screen shows battery per 12 h and uptime against the goals (≤ 20% per 12 h, ≥ 95% uptime), with a chart, the interruptions and the full log. **Export CSV** shares the data.
- iOS may report battery in 5% steps, so longer tests give more accurate numbers. Time on the charger is excluded.
- For deeper energy data, add a MetricKit (`MXMetricManager`) subscriber or use Xcode's Energy Organizer after the test.

## Not in the prototype yet (see plan roadmap)
- Live Activity + `AudioRecordingIntent` (start from Control Center or the Action button)
- Voice enrollment so "Me" is detected automatically
- Location-based auto-pause, iCloud sync, Apple Watch, StoreKit subscriptions, unit tests
