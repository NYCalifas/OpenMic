# Architecture

Diagram: [architecture/architecture.svg](architecture/architecture.svg) (edit `architecture/architecture.json`, then `make diagrams`). Feature-level reference: [HOW-IT-WORKS.md](HOW-IT-WORKS.md).

## Modules
```
┌──────────────────────── OpenMic (iOS app) ────────────────────────┐
│ Features (SwiftUI)  ──▶  RecordingCoordinator (UI façade)          │
│                           ├─ ListeningController ─┐               │
│                           └─ ConversationProcessor │  RecallEngine │
│ Services (behind protocols): AudioCaptureEngine, AppleSpeech…,     │
│   FluidAudioDiarizer, FoundationModelsSummarizer, AppleSentence…,  │
│   LocationService, NotificationService, SystemPermissions, …       │
│ Persistence: SwiftData (Conversation, TranscriptSegment,           │
│   MemoryChunk, PendingAudio, BatteryTest…)                          │
└───────────────────────────────┬────────────────────────────────────┘
                                │ depends on
┌───────────────────────────────▼────────────────────────────────────┐
│ OpenMicCore (pure Swift, no iOS frameworks, tested on Linux)        │
│ EnergyVAD · Chunker · VectorMath · HybridRanker · DateHint/PlaceHint│
│ SpeakerTurns · RetryPolicy · ListeningSupervisor · OnboardingFlow   │
│ OpenMicError · BatteryReport/UptimeTracker/CSV · Settings/Consent   │
└─────────────────────────────────────────────────────────────────────┘
```

## Data flow
```
Mic ─▶ AudioCaptureEngine (16 kHz mono, EnergyVAD gate, 0.5 s pre-roll)
        └▶ AAC clip (24 kbps, file-protected, no backup) ─▶ PendingAudio (SwiftData queue)
             └▶ ConversationProcessor
                  1. conversation closes after the silence gap (default 2 min)
                  1b. speech check (SoundAnalysis classifier): clips with no speech (typing, noise) skipped + deleted
                  2. transcribe in ≤10-min windows (Apple SpeechAnalyzer or Whisper per Settings, on device; ClipTimeline maps times); clip-by-clip fallback; Whisper listens again without name hints where speech was heard but nothing was written; NonSpeechFilter drops made-up "Thank you" lines where no speech was heard
                  3. unload Whisper, then diarize (FluidAudio, on device) → Speaker 1/2/… → voice matcher (Me, named people)
                  4. clean up the transcript (Foundation Models, ~250-word windows, TranscriptCleanup guardrails)
                  5. delete audio per "Delete audio after" (AudioRetention; ≥24 h if voice learning; never past its transcript)
                  6. summarize (Foundation Models, on device; ~1,500-word passes) → check cited statements (SummaryCheck)
                  7. chunk (~180 words, speaker-labeled) + embed → MemoryChunk
Ask ─▶ RecallEngine: date/place pre-filter → HybridRanker (0.7 semantic + 0.3 keyword) → cited answer
```
- **Live mode** processes right after a conversation closes.
- **Battery saver** and a hot device defer processing to a `BGProcessingTask` that needs external power.
- **ModelGate:** every Foundation Models request (summaries, long-transcript notes, Ask answers) goes through `ModelGate`, so only one runs at a time. Summaries also wait until 30 s after launch, and each request re-checks that Apple Intelligence is ready once its turn comes. Ask answers skip the launch wait.
- **BackgroundSafeWork:** app-open catch-up runs inside a `UIApplication` background task (`BackgroundTimeGranting`, faked in tests), so iOS never suspends OpenMic while SwiftData holds the database lock. It is cancelled when the app is backgrounded while not listening.

## Listening recovery
`ListeningSupervisor` (OpenMicCore) is a pure state machine: `idle → recovering → listening ⇄ interrupted → paused(reason)`. `ListeningController` feeds it events and performs the effects it returns.

| Event | Behavior |
|---|---|
| Call or Siri begins | `interrupted`. The open clip is closed, so nothing is lost |
| Interruption ends with `shouldResume` | Restart |
| Interruption ends without `shouldResume` | `paused`, and a notification with a **Resume Listening** action |
| Route change (AirPods, headset) | Restart with a new tap format |
| Media services reset | Rebuild the engine, then restart |
| Restart fails | Exponential backoff (0.5 s, 1 s), then `paused(restartFailed)` and a notification |
| Microphone permission revoked | `paused(permissionDenied)`, banner with Open Settings |
| iOS closes the app while listening | The intent is saved. Next launch in the foreground resumes. A background launch notifies the user |

iOS only lets the microphone start in the foreground, so every "paused" path ends in a foreground action: the notification button or opening the app.

## Errors
- Services throw `OpenMicError`. Every case has a message, a recovery (`openSettings`, `retry`, `freeUpSpace`) and an `isTransient` flag.
- Raw system errors go to `os.Logger` only.
- The UI shows one `ErrorBanner` with the matching action.

## Apple Watch backup mic (Option B)
- Watch: `WatchRecorder` (60 s AAC clips, drop silence) → `WatchLink.sendClip` (`transferFile`, unsent list kept until `didFinish`) ; `BackupMic` decides when to offer Record on Watch (core `BackupPrompt`) and stops when the iPhone listens again.
- iPhone: `PhoneWatchLink` stashes the file in `WatchInbox` with a JSON sidecar → `RecordingCoordinator.receiveWatchClip` checks core `ListeningLog.shouldKeep` (one source per moment) → `ConversationProcessor.importWatchClip` places it with core `LateClipPlacement` and queues it like any clip. Lines get `TranscriptSegment.recordedOnWatch`.

## Dependency injection
`AppServices` holds every dependency: `.live()` in the app, fakes in `AppTests`. Adding a provider, such as a BYO API key summarizer in Phase 2, means one new type that conforms to `Summarizing` or `RecallAnswering`.

## Privacy model
| Data | Where | Retention |
|---|---|---|
| Audio clips | App container, `completeUntilFirstUserAuthentication`, excluded from backup | "Delete audio after" (Right away … Never, `AudioRetention`); never outlives its transcript; ≥24 h with voice learning. Played back by `TranscriptPlayer` while kept |
| Watch backup-mic clips | Watch app container until the iPhone has them (`transferFile`, device to device), then the iPhone's audio folder | Deleted on the Watch once delivered; on iPhone like other clips. At most 2 h unsent on the Watch |
| iPhone listening log | UserDefaults (`listeningLog`) | 7 days; decides which Watch clips fill a gap |
| Transcripts, summaries, embeddings | SwiftData on device | User setting (default 30 days) |
| Location | SwiftData on device, opt-in | With the conversation |
| Cloud AI | PCC only, opt-in, **text only** | Not stored by Apple |
| Consent record | UserDefaults (version and date) | Until the app is deleted |

## Testing
- **OpenMicCore:** 49 Swift Testing tests, run on Linux in CI (`make test-core`).
- **AppTests:**
  - Listening controller: start/stop, calls, retries, relaunch.
  - Conversation processor: grouping, full pipeline, keep audio, short-conversation drop, retry → failed, summary fallback, battery saver, thermal, retention.
  - Recall: ranking, date and place filters, citations, fallbacks.
  - All with fakes and in-memory SwiftData.
