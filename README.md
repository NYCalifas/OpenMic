# OpenMic

All-day conversation capture for iPhone: on-device transcription, speaker labels, summaries with action items, and "Ask your day" recall.

[![CI](https://github.com/NYCalifas/OpenMic/actions/workflows/ci.yml/badge.svg)](https://github.com/NYCalifas/OpenMic/actions/workflows/ci.yml)

> **Status:** Phase 1 (production foundation). OpenMicCore is built and tested in CI. The app target has not had its first Xcode build yet, so expect a few small compile fixes.

## Requirements
- macOS with Xcode 27 (iOS 27 SDK). Deployment target: iOS 27.0
- iPhone 15 Pro or newer, including iPhone Duo. Summaries need Apple Intelligence
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) and [SwiftLint](https://github.com/realm/SwiftLint): `make bootstrap`

## Quick start
```sh
make bootstrap      # brew install xcodegen swiftlint
make project        # generates OpenMic.xcodeproj from project.yml
open OpenMic.xcodeproj
```
1. In Signing & Capabilities, pick your team (change the bundle ID if needed).
2. Run on a real iPhone. The Simulator has no all-day mic, so use **Today › ••• › Load sample day** there.
3. Optional: request Apple's managed **Private Cloud Compute** entitlement. Until then the app uses the on-device model.

| Command | What it does |
|---|---|
| `make test-core` | Fast unit tests for OpenMicCore (macOS or Linux) |
| `make test` | App and Core tests on the iOS Simulator |
| `make lint` | SwiftLint |
| `make testflight` | Archive and upload to TestFlight (see [docs/RELEASING.md](docs/RELEASING.md)) |

## Repository layout
| Path | What |
|---|---|
| `Packages/OpenMicCore` | Pure Swift logic with no iOS frameworks: VAD, chunking, ranking, date/place hints, speaker turns, retry policy, listening recovery state machine, onboarding rules, errors, battery math. Tested on Linux in CI |
| `App/App` | Entry point, dependency container (`AppServices`), notification "Resume" action |
| `App/Pipeline` | `ListeningController` (mic lifecycle), `ConversationProcessor` (transcribe → speakers → summary → index), `RecallEngine`, `RecordingCoordinator` (UI façade) |
| `App/Services` | iOS implementations behind protocols: capture, speech, diarization, Foundation Models, embeddings, location, system services |
| `App/Persistence` | SwiftData models and container (with corruption recovery) |
| `App/Features` | SwiftUI screens by feature (Today, Library, Conversation, Ask, Places, Settings, Onboarding, Diagnostics) |
| `App/DesignSystem` | Shared components (error banner) |
| `AppTests` | Pipeline, listening and recall tests with fakes and in-memory SwiftData |
| `docs/` | How it works, architecture, decisions, timeline, backlog, releasing |
| `scripts/` | Diagram generators (Python, no dependencies) |

## Documentation
| Doc | What |
|---|---|
| [docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md) | How every feature works and why |
| [docs/architecture/architecture.svg](docs/architecture/architecture.svg) | Diagram: hardware, models, what each generates, screens |
| [docs/timeline/timeline.svg](docs/timeline/timeline.svg) | Timeline: what was built in order, then the roadmap |
| [docs/DECISIONS.md](docs/DECISIONS.md) | Decision log |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Data flow, recovery design, privacy model |
| [docs/BACKLOG.md](docs/BACKLOG.md) · [docs/RELEASING.md](docs/RELEASING.md) | Parked ideas · TestFlight releases |

Docs are updated in the same PR as the code (see [CLAUDE.md](CLAUDE.md)); `make diagrams` regenerates both diagrams from their JSON.

## Privacy defaults
- Audio and transcription stay on the iPhone. Audio is deleted after processing unless *Keep audio* is on.
- Other speakers are anonymous per conversation (no voiceprints of other people).
- Cloud AI (Private Cloud Compute) is opt-in and receives text only.
- Consent is recorded with a version and date, and the app asks again when the terms change.

## Phase 0 battery test
Settings › Battery test results › **Start a battery test**. The app logs battery %, uptime, thermal state and every interruption every 15 minutes, with goals of ≤ 20% per 12 h and ≥ 95% uptime, and exports CSV.

## Contributing
See [CONTRIBUTING.md](CONTRIBUTING.md).
