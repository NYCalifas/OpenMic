# Decision log

Lightweight architecture/product decision records (ADR style): one row per decision Harvey made, newest first. Add a row in the same PR that acts on a decision (see [CLAUDE.md](../CLAUDE.md)).

| Date | Area | Decision | Why / alternatives |
|---|---|---|---|
| 2026-12-11 | Stability | Fix the notification-tap crash: answer notification taps on the main thread (completion-handler delegate methods) | Approved by Harvey 2026-12-11 after 1 crash report on build 202612092221 |
| 2026-12-09 | Transcription | Add Whisper large-v3 turbo (WhisperKit, on device) as a Settings choice beside Apple's transcriber; one setting covers new conversations and Re-transcribe; Re-transcribe made a priority | Harvey: "test other options that could potentially be better and more accurate"; chose "Both new and Re-transcribe" over Re-transcribe-only or two settings; approved mockups 1-3 ("Yes build this now") |
| 2026-12-09 | Places | Map controls (location button) covering a pin is not a bug; no change | Harvey: the map pans and zooms, so anything under the button can be moved into view. Found in the iPhone 15 Pro screen check |
| 2026-12-09 | Speakers | Consent to recognize someone is asked once per person and stored on their person profile (Person, dated, room for more attributes), not in the voice store; behind the scenes only | Harvey: "only one time per user", "saved in sort of like a profile for the user… later we can add more attributes", "shouldn't be something we see in the front end" |
| 2026-12-09 | Reliability | iPhone 15 Pro: diagnose first. Add MetricKit app-health reports and a 15 Pro simulator screen check; hold the proposed fixes (per-model Ask/summaries for the 3B model, Low Power Mode deferral, mid-run heat check, quiet retry when background AI is rate-limited) until real data from Lana's 15 Pro shows they're needed | Harvey: "I want to diagnose and find something that would fix it, not just blindly do changes" |
| 2026-12-09 | Speakers | Relabel confidence is a Settings picker (Learning Voices › Voice match): Stricter 0.80 / Balanced 0.72 default / More matches 0.66 | Harvey asked for a confidence control; chose the 3-word picker (V2) over a 0.62–0.85 slider (V1) from simulator mockups |
| 2026-12-09 | Speakers | After naming, matching lines take the name only at ≥ 0.72 and only if closer to that person than anyone else named; changed lines flash yellow and an Undo toast says "Also labeled N lines as <name> by voice" | Harvey chose "Build as shown" from real simulator mockups; positional guessing ruled out (2026-12-08) |
| 2026-12-09 | Places | No change to the Places map view on iPhone Duo (folded or open); backlog polish item dropped | Harvey reviewed real simulator screenshots of the current layout and two bottom-control options |
| 2026-12-09 | Design | Icon D wave bars use a dark fill in Tinted and Clear | Harvey chose "Stronger bars" from a before/after mockup; the pale bars nearly vanished at Home Screen size |
| 2026-12-09 | Design | App icon is option D, Wave + Transcript: a glass transcript card with the coral waveform pill in front, built as a layered Icon Composer `.icon` (replaces the flat 2026-12-05 icon) | Harvey picked D from 4 Liquid Glass mockups (A Glass Wave was recommended for continuity; B Talk Bubble; C Listening Rings) |
| 2026-12-08 | Audio | Tap-to-play is hidden while Delete audio after is Right away (default); it shows only after the user picks 7 days or longer, never for the 24 h voice-learning hold | Harvey: no reference to tap-to-play until the user changes the default in Settings |
| 2026-12-08 | Speakers | After you name someone, relabel the rest of that conversation right away, strong matches only | Harvey: "Yes, as long as it is accurate" |
| 2026-12-08 | Capture | Short-conversation auto-delete (under 8 words) stays as is; a Settings choice is parked to review later | Harvey: "Let's review this later" |
| 2026-12-08 | Watch | Build Option B (Watch as backup mic) now | Harvey: "Yes complete this now"; battery test still open |
| 2026-12-08 | Ask | Match by meaning with a bundled MiniLM model (all-MiniLM-L6-v2, ~23 MB, offline); keep 70% meaning / 30% keywords | Chosen by Harvey over Apple's NLContextualEmbedding (download, tuned for classification, not similarity) and MiniLM + AI re-check (+1-2 s per question). Apple's sentence model fails on iOS 27 |
| 2026-12-08 | Ask | Keyboard closes after a question is sent (no change); backlog item to keep it open dropped | Harvey doesn't want the keyboard to stay up |
| 2026-12-08 | Audio | Tap a line to hear it (Play in the sentence menu + floating follow-along player, stops at paragraph end unless Keep Playing; listening pauses) and "Delete audio after" (Right away / 7 / 30 days / 1 year / Never, never longer than the transcript) replaces Keep audio | Approved by Harvey 2026-12-08 (A + B + C). Revisits the 2026-12-06 Keep audio item: playback now gives kept audio a use, and a time limit protects privacy |
| 2026-12-08 | Releases | One `main` branch (short-lived branches, one PR per fix); TestFlight builds only from `main`; Xcode Cloud tests and uploads | Approved by Harvey 2026-12-08. Industry standard; replaces builds from local merges on the Mac. Alternatives: keep long-lived branches, or main with Mac-only builds |
| 2026-12-07 | Stability | One Foundation Models request at a time; summaries wait 30 s after launch (crash fix, build 202612072255) | Approved by Harvey 2026-12-07 after 3 launch crashes in FoundationModels on build 202612070530 |
| 2026-12-08 | Speakers | Unknown lines are labeled only by a strong voice match (no positional guessing), and naming a line teaches that voice (Me, or a remembered person with consent) | Requested by Harvey 2026-12-08; consent rule for other people's voiceprints still applies |
| 2026-12-08 | Speakers | When voices can't be separated, show the reason, hold audio 24 h for Find Speakers Again, and let any paragraph or line be named (You, a person, Someone New) | Approved by Harvey 2026-12-08; speakers couldn't be named when the split failed |
| 2026-12-08 | Accuracy | All three fixes: continuous transcription in ≤10-min windows, transcript cleanup (As heard / Light / Smart, Smart default, heard text kept), summaries in smaller passes and checked against the transcript | Harvey chose "All three" 2026-12-08 |
| 2026-12-08 | AI providers | Hide the cloud summaries (PCC) switch; summaries and answers run on device only for now | The switch never worked: PCC needs Apple's managed entitlement (Small Business Program, under 2M downloads, request at developer.apple.com/private-cloud-compute), so the app silently stayed on device |
| 2026-12-07 | Email minutes | Phase 1 built: ✉︎ compose + Minutes ready notification, you always tap Send; auto-send (phase 2) not started | Approved by Harvey 2026-12-07 |
| 2026-12-07 | Processing queue | Built: one conversation at a time, oldest first, Processing N of M, Now/Next badges, failed clips kept with Try Again | Approved by Harvey 2026-12-07 (was on hold) |
| 2026-12-06 | To-dos | Review To-dos card (no owner or idea-like), Not a to-do remembered so it isn't re-created; to-dos only for real commitments | Approved by Harvey 2026-12-06 |
| 2026-12-06 | Transcript | Paragraphs view by default (same speaker, split at speaker change, >10 s pause, 60 s, gaps); Lines still available | Approved by Harvey 2026-12-06 |
| 2026-12-06 | To-dos | Layout A: Mine · Others · Done tabs grouped by date; Unassigned owners with a Needs an Owner card; People list (no voice data) | Overlapping tabs and raw "Speaker 2" owners were confusing |
| 2026-12-06 | Docs | Docs-as-code: reference, decisions, timeline and architecture diagram live in the repo and are updated in every PR; CI enforces it | Harvey wants docs that update whenever the app changes |
| 2026-12-06 | Summaries | Lists of 3+ items are always bullets (enforced in code); no repeated facts; say "you", never the owner's name | Grocery list came out as one sentence |
| 2026-12-06 | Summaries | Keep "you" on screen; owner's name only in shared minutes (backlog). No multi-name aliases | Minutes may be shared, so his real name goes on his items |
| 2026-12-06 | Summaries | Conversation types: Meeting minutes + Everyday "Gist", auto-detected, tap to override | Meetings need standard minutes; everyday talk needs the gist |
| 2026-12-06 | Summaries | Format A (short paragraphs + bullets) default; B topic headings kept for long talks later | One dense paragraph was hard to skim |
| 2026-12-06 | Email minutes | Plan approved: A one-tap email + B prompt (on device), then C auto-send (needs a sender + privacy review). Not built yet | iOS can't send mail silently, so auto-send needs a service or OAuth |
| 2026-12-06 | Processing queue | On hold (oldest first, "2 of 4", Try Again) | Harvey to decide |
| 2026-12-06 | Keep audio | Revisit later: clearer wording, playback, re-transcribe, re-label | Costs ~12 GB/yr at 3 h/day with little benefit today |
| 2026-12-06 | Watch | Build Option A (remote + glance) now; B (backup mic) next; C (2nd mic all day) only if B proves value | watchOS can't start the mic or stream in the background |
| 2026-12-06 | Watch | Flag this moment: 45 s before + 15 s after; placement is a Settings choice, Double Tap by default; button fallback on older Watches | Harvey's idea; one gesture without looking |
| 2026-12-06 | Ask | Personalized suggestions in 3 layouts, user picks in Settings (A Smarter list default) | Harvey liked all three |
| 2026-12-06 | Release | Upload with an App Store Connect API key (Admin role; App Manager can't use cloud signing) | Xcode sign-in kept expiring and blocking uploads |
| 2026-12-05 | Ask | Send after pause picker: Fast 1 s (default) / Normal 1.5 s / Relaxed 2.5 s | 1.5 s felt slow |
| 2026-12-05 | Speakers | Learn your voice as "Me"; remember others only with an in-app consent checkbox; off by default; separate 24 h audio hold toggle | Speaker ID is core; BIPA/TX/WA require consent. Consent links and geofences rejected as unfriendly |
| 2026-12-05 | Crash reports | TestFlight crash reports only; never connect Harvey's iPhone | Harvey's preference |
| 2026-12-05 | Mic choice | Plain grey "iPhone/AirPods" in the listening bar + press-and-hold flyout + Control Center + Live Activity | Quick access without a loud chip |
| 2026-12-05 | Listening | Auto-resume every 5 s, gap markers with reasons, "Listening stopped" alert | Silent gaps were the biggest trust risk |
| 2026-12-05 | Ask / retention | Retention archives: transcripts removed, summaries/to-dos stay searchable. Compact int8 index | Recall must outlive the 30-day transcript window |
| 2026-12-05 | Ask | Chat-style thread, composer at the bottom; speak to ask (off by default) | TestFlight feedback |
| 2026-12-05 | Editing | Transcript is the source of truth; tap-to-source links; To-dos tab; Reminders sync | Trust and correctability |
| 2026-12-05 | Places | Opt-in location tags + Places map; one pin per place, smart names | Recall by place ("what did we discuss at the gym") |
| 2026-12-05 | Release | TestFlight internal testing first; build number = UTC timestamp | Personal testing before any launch |
| 2026-12-05 | AI providers | Pluggable: Apple PCC (Phase 1), bring-your-own API key + Sign in with ChatGPT (Phase 2), MCP connector (Phase 4) | Users want the AI they already pay for; consumer Claude subscriptions can't be used in third-party apps |
| 2026-12-05 | Architecture | Hybrid: audio and speech on device; cloud LLM opt-in, text only | Compared on-device, hybrid and cloud on cost and privacy |
| 2026-12-05 | Market | Solo professionals first, US launch, freemium + Pro (~$12.99/mo) | From the market analysis |
| 2026-12-05 | Devices | iPhone 15 Pro and newer, including iPhone Duo | Needs Apple Intelligence |
