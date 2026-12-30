# Backlog

Ideas and decisions parked for later. Move an item into a PR when it's picked up, and remove it (or mark it built) in the same PR.

Last reviewed against `main`, the CHANGELOG and the timeline on 2026-12-09 (through PR 20 and App health, TestFlight 202612090548).

## Release
- **Privacy policy and legal review of voiceprint consent before public launch.** Remembering other people's voices uses an in-app checkbox ("I confirm [name] agreed to be recognized") for personal testing. Before launch, get counsel to review it against biometric laws (Illinois BIPA, Texas CUBI, Washington), write the retention and deletion policy, and update the privacy policy and App Store privacy labels.

## Reliability (iPhone 15 Pro)
- **Waiting on MetricKit data from Lana's iPhone 15 Pro** (Harvey 2026-12-09: diagnose first). Audit found nothing that needs a newer chip, but these fixes are parked until the App health reports show they're needed:
  - The 15 Pro runs Apple's small on-device model (AFM 3 Core, 3B; 8K context from iOS 27.2), while 17 Pro / Air / 18 Pro / Duo run AFM 3 Core Advanced (20B). Apple says the 3B model is weaker at tool calling (Ask uses 3 tools). Idea: read `SystemLanguageModel.default.variant` and `contextSize`, simpler Ask path on the 3B model, size summary passes from `contextSize` (fixed 1,500 words today).
  - Low Power Mode: defer processing to charging, like Battery saver ("Near real-time" is the default).
  - Re-check thermal state between conversations, not only when a processing run starts.
  - Background Foundation Models calls can be rate-limited: retry quietly instead of showing a banner.

- **Layout at iPhone 15 Pro width (393 pt), to revisit later** (Harvey 2026-12-09). From the 15 Pro simulator screen check (gallery: https://claude.ai/artifact/Ken5vvjUUwyKFkhwwdo6Uu). Today tiles: leave as is for now. Map controls over pins: not an issue (map pans and zooms). Proposed, not yet approved:
  - Ask: more padding in suggestion bubbles, shorter hint text at large sizes, suggestions scroll above the question box when the keyboard is up.
  - To-dos: conversation names may use two lines at large text sizes.
  - Settings: "New conversation after" choice on the same row (shorter "2 min" when tight).

## Summaries
- **Topic headings (format B) for long conversations.** Format A (short paragraphs, a blank line between topics, bold label plus bullets for related points) shipped as the default on 2026-12-06. Harvey wants B, a bold heading per topic with a one-line takeaway and bullets, combined with A later when a conversation has enough substance to warrant separate sections. One idea: switch to headings automatically for long, multi-topic conversations (for example 3+ topic groups or 20+ minutes). Mockup: `OpenMic-mockups/summary-format/sum-B.png`.

- **Your name in shared minutes (Harvey said yes to the backlog 2026-12-06).** On screen, summaries say "you". **Emailed minutes already do this** (Settings › Meeting Minutes › "your name instead of you", built in email minutes phase 1). Still to do: the same for the Share sheet and exports, so "Harvey: Send the revised deck" reads correctly for others. Could be a Share option ("Use my name") rather than always on.
- **Email minutes phase 2: auto-send (option C).** Harvey picked A + B + C and approved the plan on 2026-12-06. **Phase 1 (A ✉︎ button + B "Minutes ready" notification) is built** (build 202612070530); see HOW-IT-WORKS §6. Mockups: `OpenMic-mockups/email-minutes/`.
  - Phase 1 leftovers: a per-calendar choice ("Only work-calendar meetings" shipped as "Only meetings on my calendar"), and "Always" send (needs phase 2).
  - Phase 2, auto-send (C): needs a sender. Option 1 is an OpenMic mail service (`minutes@openmic.app` via SES or Postmark, SPF, DKIM and DMARC, about $0.10 per 1,000 emails), which sends minutes text only, never audio or transcripts. Option 2 is the user's own account through OAuth (Microsoft Graph `Mail.Send`, Gmail API `gmail.send`), which needs app verification and per-provider work. Rules: work calendar, attendee domain, or any meeting. Each meeting shows "Sent to work · time".
  - Before C: privacy policy update (minutes leave the device), opt-in consent, a delivery log, and rate limits.
- **More conversation types.** Phone call and lecture or class formats (shown as "Coming later" in the type menu). Meeting minutes and the Gist shipped 2026-12-06.
- **Meeting detection follow-ups (parked 2026-12-12).** Shipped: unscheduled meeting start/end, split, Outcomes, Settings › Meetings. Later:
  - Optional consent notice for calls ("this call is being recorded"), Harvey's idea on the 2026-12-12 call.
  - Drag to move a detected meeting's start or end (today: Split or Not a meeting only).
  - Learn the thresholds from your fixes (Split / Not a meeting) instead of fixed numbers.
  - Topic change as a back-to-back signal (today: greetings, closings, new voices, typical lengths).

## Places
- ~~**Folded iPhone Duo polish.**~~ Dropped 2026-12-09: Harvey reviewed real Duo simulator screenshots (folded/open, upright/sideways; current vs. bottom-panel and one-row options) and decided the Places map view needs no change.

## Ask
- ~~**Smarter Ask: matching by meaning.**~~ Built 2026-12-08 with a bundled MiniLM model (Harvey chose it over Apple's NLContextualEmbedding and an AI re-check). Still open: an on-device AI re-check of the top 20 passages if answers need it.
- **Follow-ups on the Watch.** Built on iPhone 2026-12-13; the Watch's voice Ask still answers each question on its own. Pass the last question with each Watch ask if it is wanted.

## AI providers (roadmap, plan §3a)
- **Cloud summaries (Apple Private Cloud Compute).** Hidden since 2026-12-08 (Harvey chose to hide the switch): it needs Apple's managed entitlement. Revisit by applying at developer.apple.com/private-cloud-compute (free; Small Business Program, under 2M downloads).
- **Bring your own AI (Phase 2).** Use an API key the user already pays for (stored in Keychain), and Sign in with ChatGPT for Plus/Pro plans. Text only, opt-in.
- **MCP connector (Phase 4).** Let the user's Claude or ChatGPT app ask questions about their day.

## Capture
- **More uses for kept audio.** Mostly done: tap a line to hear it and Settings › Privacy › "Delete audio after" (PR 10, build 202612081438; Play stays hidden until audio is kept 7 days or longer, PR 14, build 202612081804), with a storage estimate under the setting. Find Speakers Again re-runs the voice split (build 202612080506), and tagging a line teaches that voice (build 202612080555). Still open:
  - ~~Re-transcribe an old conversation with a better model.~~ Built 2026-12-09 (next build), with a Settings choice of engine: Apple or Whisper large-v3 turbo (Harvey). Still open: measure Whisper speed and battery on iPhone 15 Pro; consider NVIDIA Parakeet (already available through FluidAudio) as a third engine if Whisper is too slow.
- **Whisper in very loud places, next steps** (measured 2026-12-29 with computer speech; the re-listen fix found 61% of the words in very loud cafe noise).
  - A stretched word hides a gap: when Whisper skips words it can stretch the next one over 6 to 8 s, so the skipped part counts as written and that line starts up to 8 s early.
  - Try a stretch that gave nothing once more in shorter pieces.
  - Background chatter alone can add a made-up line (4 of 20 one-minute runs). Drop re-heard lines Whisper is unsure about, then measure again.
- **Auto-delete short empty conversations: a Settings choice? (review later)** Already built-in, with no setting: a conversation with fewer than 8 words after transcription is deleted with its audio (`ConversationProcessor.minimumWords`). Harvey 2026-12-08: review later. Details below are parked until then.
  - Proposed rule, delete only if all of these are true:
    - 19 seconds or shorter.
    - No summary, to-dos or key points.
    - Under 10 words in the transcript.
    - Never edited, renamed or pinned, and not still processing.
  - Open questions:
    - Which options the toggle offers (for example, the length threshold).
    - Whether to clean up existing conversations or only new ones.
- **Share into OpenMic (approved by Harvey 2026-12-05, not started).** Phone and FaceTime calls pause OpenMic, so the call itself isn't captured. iOS can record calls itself, saving the recording and transcript to Apple Notes.
  - A Share extension imports those call recordings, and any other audio file (Voice Memos, Files).
  - OpenMic transcribes and labels speakers on device, the same as live capture.
  - The recording goes on the timeline at the call's time and fills in the matching "Paused (call)" gap marker.
  - Optional: a Shortcuts action, "Add recording to OpenMic".
  - Open questions:
    - Read the call's start time from the file's metadata or creation date, or ask the user.
    - The other caller's consent: Apple's call recording already announces itself to everyone on the call.

## Layout and labels (saved for the end)
- **Clearer labels for the two "redo" rows in Settings** (Harvey 2026-12-10, from a screenshot; no app change now). "Re-transcribe kept audio · Start" and "Redoing 1 of 30…" sit close together and read like the same thing.
  - **Re-transcribe kept audio** (Re-transcribe section): hears the saved audio again with the chosen engine (Apple or Whisper). Counts conversations that still have audio (42 in the screenshot). Queued, runs only while charging.
  - **Redo older conversations** (Transcripts section): keeps the words, re-runs cleanup and the summary check on conversations summarized before checks existed (30 in the screenshot). It runs only when the user taps "Redo N Older Conversations", right away, not on the charger.
  - Ideas: rename to "Hear again with Whisper/Apple" vs. "Tidy up older transcripts"; put both under one "Older conversations" header with one-line explanations; show both counts the same way. Mockups before building.

## Apple Watch app
Options A and B are built (A in build 202612060335, B in build 202612080402). What's left is marked below. Mockups: [gallery](https://claude.ai/artifact/FyCuJ7et4f6CJbRNLJxhx5), PNGs in the project files under `OpenMic-mockups/watch/` (W1–W10, D1). Next: the Option B battery test, then decide whether C is worth it. Battery numbers are estimates until measured.

Priority: **P1** = first Watch release, **P2** = next, **P3** = later or only if testing shows value.

**watchOS rules that shape this list**
- The Watch mic starts only from a tap while the app is open. It can keep recording in the background after that.
- After a call or Siri interrupts it, it can't restart on its own; the user must tap again.
- No reliable live streaming to iPhone in the background. Audio is sent as files over WatchConnectivity (about 11 MB per hour at speech quality).
- iPhone keeps doing transcription, speaker ID, summaries and Ask. The Watch records, shows and controls.

### Option A: remote and glance (BUILT 2026-12-06 except where marked)
| Item | Priority | Status | Notes |
|---|---|---|---|
| watchOS target and shared code | P1 | Built | watchOS 27 app in `project.yml`, reuse `OpenMicCore` types (`MicChoice`, `ListeningSupervisor.State`). |
| iPhone ↔ Watch link | P1 | Built | `WCSession`: status via application context, commands (pause, resume, switch mic) via messages, a queue when out of reach. |
| Main screen (W2) | P1 | Built | Status, timer, mic name in grey, Pause in the glass toolbar, matching the iPhone listening bar. |
| Press and hold: Pause and mic choice (W3) | P1 | Built | Same flyout as iPhone: Pause, iPhone, AirPods. |
| Complications (W1) | P1 | Built | WidgetKit corner gauge and rectangular "Listening · 2h 12m · iPhone"; refresh from the app group on state change. |
| Watch Control Center control (W7) | P1 | **Open** | Not built yet: iPhone has a Control Center mic control; the Watch doesn't. Reuse `MicControlIntent` / App Intents for pause and resume. |
| To-dos › Mine (W6) | P1 | Built | Open items with complete, haptic and Undo; syncs back to iPhone (and Reminders if on). |
| Flag this moment (Harvey's idea, 2026-12-06; placement is a Settings choice, default Double Tap only) | P1 | Built | One tap on the Watch (main screen button, complication, Control Center, or Double Tap gesture) marks that something important was just said. iPhone bookmarks the last ~45 s (adjustable 30–60 s) plus the next ~15 s, highlights those transcript lines, lifts them into the summary's key points, suggests a to-do from them, and Ask can filter "flagged". Works offline: the Watch stores the timestamp and syncs it later. A short haptic confirms. |
| Quick Ask by voice (W4, W5) | P2 | Built | Watch dictation on device, send text only to iPhone, return a short answer with its source and "Open on iPhone". |
| Smart Stack widget (W7) | P2 | **Open** | Relevance-ranked while listening; shows next to-do. |
| Gap alert on wrist | P2 | Built | The iPhone's "Listening paused/stopped" alerts show on the Watch with a "Record on Watch" button (Option B). |
| Double-tap / wrist gesture to pause | P3 | Dropped | Double Tap is used for Flag this moment, so it can't also pause. |
| Today glance (conversations, talk time) | P3 | **Open** | Read-only version of the iPhone Today tiles. |

### Option B: Watch as backup mic (BUILT 2026-12-08 except the battery test)
Harvey: "Yes complete this now" (2026-12-08). Built to mockups W8, W9 and D1.
| Item | Priority | Status | Notes |
|---|---|---|---|
| Watch recorder | P1 | Built | `AVAudioRecorder` 16 kHz mono AAC (24 kbps, ≈ 11 MB/h), 60 s clips like iPhone; silent clips (peak below −45 dBFS) are dropped on the Watch. Audio background mode keeps it recording after the wrist drops. |
| "iPhone stopped" prompt (W8) | P1 | Built | Card with haptic when the iPhone reports interrupted/recovering/paused, or has been out of reach for 60 s while listening. The iPhone's "Listening paused/stopped" alerts mirrored to the Watch get a "Record on Watch" button. |
| Recording screen (W9) | P1 | Built | Timer, live level, "N clips waiting to sync", Stop. Double Tap still flags. |
| Clip sync to iPhone | P1 | Built | `transferFile` with clip metadata; the Watch deletes a clip once delivered and re-sends after relaunch. iPhone stashes it in a WatchInbox first, so nothing is lost if iOS suspends the app. |
| Fill the gap on iPhone (D1) | P1 | Built | One source per moment: a Watch clip is used only when the iPhone wasn't listening, or was listening but heard no speech then. It joins the nearest unfinished conversation (or starts its own), is transcribed and diarized on iPhone, and lines show a "Watch" label; the pause marker reads "Apple Watch recorded". |
| Watch option in the mic menu | P2 | Built | Third row in W3: Record on Watch / Stop Watch Mic (enabled while the iPhone isn't listening). |
| Interruption recovery | P2 | Built | After a call or Siri the Watch keeps what it has, buzzes and shows a "Continue Recording" notification and button (watchOS won't restart the mic by itself). |
| Watch battery test | P1 | Open | Measure on Harvey's Series 11; confirm or replace the 10–15% per hour estimate. |
| Storage limit on the Watch | P2 | Built | 2 h of unsent audio (≈ 22 MB): warning at 80%, recording stops at the cap. |
| Stop when iPhone is back | P2 | Built | When the iPhone reports it's listening again, the Watch stops recording with a haptic. |

### Option C: second mic all day (P3, about 3–5 weeks on top of B)
Only if B testing shows clear value. AirPods already pick up the wearer's voice best.
| Item | Priority | Effort | Notes |
|---|---|---|---|
| Dual-mic session (W10) | P3 | 3 days | Watch records alongside iPhone for the whole session; battery shown on screen. |
| Clock alignment | P3 | 3 days | Timestamps plus cross-correlation of loudness to line up within about 20 ms. |
| Best source per moment | P3 | 4 days | Pick the clearer mic by signal-to-noise and ASR confidence; transcribe once, no duplicates. |
| "You" tag from wrist loudness | P3 | 4 days | Own-voice detection from the Watch/iPhone level ratio; feeds `OwnerVoice` without a voiceprint. |
| Battery guardrails | P3 | 1 day | Auto-stop the Watch mic below a set battery level; Low Power Mode respected. |

### Open questions
- ~~Which Watch models to support~~: answered. Any Watch on watchOS 27; Watches without Double Tap get the button fallback.
- ~~Same TestFlight build as iPhone?~~: answered. Yes, the Watch app ships inside the iPhone build.
- Whether "Record on Watch" should also be offered for in-person moments when the phone is in another room on purpose.
