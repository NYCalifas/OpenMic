## What changed
<!-- One or two lines, user-facing first. -->

## Why
<!-- The problem, feedback or decision behind it. -->

## How it was tested
- [ ] `make test-core`
- [ ] App build and tests on the simulator (`make test`) or on device
- [ ] State shown in more than one place (app, Lock Screen / Dynamic Island, Control Center, Watch): it comes from one source, and a test checks every place agrees, including after a call, another app, a stop and a relaunch

## Docs (required, see CLAUDE.md)
- [ ] `CHANGELOG.md` updated (Unreleased)
- [ ] `docs/HOW-IT-WORKS.md` updated for any behavior change
- [ ] `docs/timeline/timeline.json` updated and `make diagrams` run (feature shipped, build uploaded, backlog item moved)
- [ ] `docs/architecture/architecture.json` updated and `make diagrams` run (model, service, hardware or data store changed)
- [ ] `docs/DECISIONS.md` row added for any new decision
- [ ] No doc change needed: PR has the `no-docs` label
