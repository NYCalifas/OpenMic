# Changelog

All notable changes to this project are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versioning: [SemVer](https://semver.org/).

## [Unreleased]
### Changed
- Ask is now a chat-style thread. The question field is pinned at the bottom in a Liquid Glass bar above the keyboard and tab bar (TestFlight feedback).
### Added
- TestFlight pipeline: `make archive` / `make testflight`, automatic signing through Config/Signing.xcconfig plus a gitignored Local.xcconfig, ExportOptions, export compliance key, placeholder app icon, and docs/RELEASING.md.
### Fixed
- Onboarding hung or crashed on the speech permission step (Swift 6 isolation). Permission prompts now time out with Try Again, and speech can be skipped.
- Main-actor closures ran on background queues: audio tap, background task handler, expiration handler.

## [0.2.0] - Phase 1 foundation
### Added
- **OpenMicCore** Swift package with 49 unit tests, run on Linux in CI.
- **Listening recovery:** a state machine handles calls, Siri, route changes, media-services resets and iOS closing the app. Restarts use backoff, and a "Resume Listening" notification action appears when the app can't restart on its own.
- Listening intent is saved and restored on the next launch.
- **Onboarding and consent:** welcome, privacy, consent acknowledgements, microphone, speech, notifications, optional Places, and AI provider steps. Consent is recorded with version and date.
- `OpenMicError` with plain-language messages and recovery actions, plus an in-app error banner.
- Dependency injection (`AppServices`) and app tests with fakes for the pipeline, listening and recall.
- XcodeGen project, SwiftLint, Makefile, GitHub Actions CI, and docs.

### Changed
- `RecordingCoordinator` is split into `ListeningController` and `ConversationProcessor`.
- Transcription failures retry up to 3 times per clip without blocking other clips.
- Summary failures keep the transcript searchable with a fallback title.
- The data store recovers from corruption instead of crashing at launch.
- Swift 6 language mode.

### Fixed
- The VAD hangover could end a frame late because of floating-point drift.
- A place query such as "at the office" could match "Office Annex" over "Office".

## [0.1.0] - Prototype
- Initial prototype: background listening, on-device transcription, diarization, summaries, recall, Places and battery test logging.
