# OpenMic: notes for Claude and other contributors

iOS (Swift 6, SwiftUI, iOS 27) app that listens all day, transcribes on device, labels speakers, summarizes, and answers questions about past conversations. See [README.md](README.md) and [CONTRIBUTING.md](CONTRIBUTING.md) for build and code rules.

## Keep the docs current (required in every PR)
The docs are code: they live in this repo and change in the same PR as the behavior they describe. A PR that changes behavior without the matching doc update is not done.

| When a PR… | Update |
|---|---|
| Adds or changes anything a user can see or do | `CHANGELOG.md` (Unreleased) and the matching section of `docs/HOW-IT-WORKS.md` |
| Ships a feature, a TestFlight build, or moves a backlog item | `docs/timeline/timeline.json` (add or re-status the item, keep order oldest → newest), then `make diagrams` |
| Adds, removes or rewires a model, service, hardware input or data store | `docs/architecture/architecture.json`, then `make diagrams`; and `docs/ARCHITECTURE.md` if the data flow changes |
| Records a decision Harvey made (a choice between options, a rule, a rejected idea) | A row in `docs/DECISIONS.md` (newest first) |
| Parks an idea or plan for later | `docs/BACKLOG.md`; and a `later` item in the timeline if it is on the roadmap |

- `make diagrams` regenerates `docs/timeline/timeline.svg` and `docs/architecture/architecture.svg`. Never hand-edit the SVGs.
- CI runs `make docs-check` (SVGs match their JSON) and fails a PR that changes app code without touching `docs/` or `CHANGELOG.md`. For a change with no user-visible or architectural effect (a refactor, a test), add the `no-docs` label to the PR.
- The shareable "OpenMic: How It Works & Timeline" doc is a published copy of these files. After a docs change merges, refresh it from the repo (same sections, re-export the two diagrams as PNG).

## Working rules
- Harvey reads on a phone: concise bullets, plain words, industry standards.
- UI choices: show image mockups before building, and offer choices in Settings where it makes sense.
- Privacy: audio never leaves the iPhone; cloud AI is opt-in and text only; never store another person's voiceprint without their recorded consent.
