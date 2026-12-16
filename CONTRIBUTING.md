# Contributing

## Workflow
- Branch from `main` (`feature/…`, `fix/…`, `phase-N/…`) and open a pull request. `main` is always releasable.
- CI must pass: Core tests (Linux), SwiftLint, and the iOS Simulator build and tests.
- Use [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `refactor:`, `test:`, `docs:`, `ci:`).
- Add an entry to `CHANGELOG.md` under *Unreleased* for user-visible changes.
- Update the docs in the same PR: `docs/HOW-IT-WORKS.md`, the timeline and architecture JSON (`make diagrams`) and `docs/DECISIONS.md`. The checklist is in [CLAUDE.md](CLAUDE.md); CI checks it.

## Code guidelines
- Swift 6 language mode with complete concurrency checking. UI and pipeline types are `@MainActor`; audio-thread code is isolated and lock-protected.
- Put logic that doesn't need iOS frameworks in **OpenMicCore** and test it there. It runs anywhere and is the fastest feedback loop.
- New system dependencies go behind a protocol in `App/Services/ServiceProtocols.swift`, with a live implementation and a fake in `AppTests/Fakes.swift`.
- User-facing failures are `OpenMicError` cases with a message and a recovery. Never show raw system errors.
- Follow Apple's Human Interface Guidelines: Liquid Glass materials, Dynamic Type, VoiceOver labels, and readable widths on iPhone Duo.
- Performance: keep the main thread for drawing. Searches, model calls and audio work run off it (a background `ModelContext` for SwiftData). Don't rebuild derived data in a view's `body`; keep it in a `DerivedCache` (App/Support), which rebuilds only when the models it read change. Load each AI model once and share it. Add or tighten a budget in `PerformanceBudgetTests` when you touch a heavy path, and never loosen one to pass.
- Privacy: no audio or transcript leaves the device unless the user opted into a cloud provider, and then text only.

## Tests
- Swift Testing (`import Testing`, `@Test`, `#expect`).
- `make test-core` for Core and `make test` for everything.
- **One source of truth for state shown in several places.** The app, Lock Screen / Dynamic Island, Control Center and Watch must all derive "listening" (and any other shared state) from `ListeningSupervisor`, never keep their own copy. Each surface gets a test that walks the recorder through calls, other apps, stops and relaunches and checks it agrees (see `LockScreenCardTests`, `LiveActivityManagerTests`).
- Code that only runs on a device (ActivityKit, AVAudioSession, WatchConnectivity) goes behind a small protocol so tests can use a fake, as `LiveActivityHost` does.
