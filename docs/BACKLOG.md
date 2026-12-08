# Backlog

Ideas and decisions parked for later. Move an item into a PR when it's picked up.

## Release
- **Privacy policy and legal review of voiceprint consent before public launch.** Remembering other people's voices uses an in-app checkbox ("I confirm [name] agreed to be recognized") for personal testing. Before launch, get counsel to review it against biometric laws (Illinois BIPA, Texas CUBI, Washington), write the retention and deletion policy, and update the privacy policy and App Store privacy labels.

## Design
- **Layered Liquid Glass app icon.** Build a layered version of the current waveform icon in Apple's Icon Composer (`.icon`), with separate background, glow and bars layers, plus light, dark and tinted appearances. The current flat 1024 px icon stays until then. Harvey approved the current icon on 2026-12-05.

## Summaries
- **Topic headings (format B) for long conversations.** Format A (short paragraphs, a blank line between topics, bold label plus bullets for related points) shipped as the default on 2026-12-06. Harvey wants B, a bold heading per topic with a one-line takeaway and bullets, combined with A later when a conversation has enough substance to warrant separate sections. One idea: switch to headings automatically for long, multi-topic conversations (for example 3+ topic groups or 20+ minutes). Mockup: `OpenMic-mockups/summary-format/sum-B.png`.

- **Your name in shared minutes (Harvey said yes to the backlog 2026-12-06, not started).** On screen, summaries say "you". When minutes are shared or exported (Share), write the owner's first name (Settings › Your Voice) in place of "you" on their items and to-dos ("Harvey: Send the revised deck"), so they read correctly for others. Could be a Share option ("Use my name") rather than always on.
- **Email meeting minutes to work (Harvey picked A + B + C and APPROVED the plan on 2026-12-06). Phase 1 (A + B) BUILT 2026-12-07; phase 2 (C, auto-send) not started.** Phase 1 note: "Only work-calendar meetings" shipped as "Only meetings on my calendar" (no per-calendar choice yet). Mockups: `OpenMic-mockups/email-minutes/`. Works with any address (Microsoft 365, Gmail, …).
  - Settings › Meeting Minutes: work email, Send = Ask (default) / Always / Never, "Only work-calendar meetings", include toggles (decisions and action items, discussion, use my name instead of "you", full transcript off).
  - Phase 1, on device, no server: A = ✉︎ button on a meeting opens `MFMailComposeViewController` (or the share sheet / `mailto:` if Mail isn't set up) with the minutes as HTML plus plain text. B = a local notification when minutes are ready, with actions Send / Review First / Not Now. Send opens the same compose sheet, because iOS won't let an app send mail silently.
  - Phase 2, auto-send (C): needs a sender. Option 1 is an OpenMic mail service (`minutes@openmic.app` via SES or Postmark, SPF, DKIM and DMARC, about $0.10 per 1,000 emails), which sends minutes text only, never audio or transcripts. Option 2 is the user's own account through OAuth (Microsoft Graph `Mail.Send`, Gmail API `gmail.send`), which needs app verification and per-provider work. Rules: work calendar, attendee domain, or any meeting. Each meeting shows "Sent to work · time".
  - Before C: privacy policy update (minutes leave the device), opt-in consent, a delivery log, and rate limits.
- **More conversation types.** Phone call and lecture or class formats (shown as "Coming later" in the type menu). Meeting minutes and the Gist shipped 2026-12-06.

## Places
- **Folded iPhone Duo polish.** On the folded screen, the filter chips sit too close to the status bar, and the location button covers a map pin. Fix the top padding and the button position.

## Ask
- **Smarter Ask: matching by meaning.** On iOS 27.2, `NLEmbedding.sentenceEmbedding` returns nil, so Ask currently matches on words only (the keyword fallback added in build 8). Switch the embedder to `NLContextualEmbedding` (on device) so paraphrases match. Chunks stored without a vector get one automatically once the embedder works (`upgradeLegacySummaries`).
- **Keyboard after sending.** It currently closes after a question so the answer is easy to read. Harvey is testing how this feels. Revisit keeping it open for follow-up questions.

## Capture
- **Revisit "Keep audio recordings" (Harvey 2026-12-06: backlog, revisit later).** Today keeping audio only lets "This is me" / "Remember voice" learn from older conversations; there is no playback. It costs about 12 GB a year at 3 h/day. Audio never leaves the iPhone and is excluded from backups.
  - Clearer Settings wording that says what it does and what it costs.
  - Features that would make it worthwhile: tap a transcript line to hear it, re-transcribe with a better model, and re-run speaker labels after naming someone.
- **Auto-delete short empty conversations (Settings toggle with options, details TBD).** Harvey is leaning toward a Settings toggle and is still deciding the details.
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

## Apple Watch app
Design only, nothing built. Mockups: [gallery](https://claude.ai/artifact/FyCuJ7et4f6CJbRNLJxhx5), PNGs in the project files under `OpenMic-mockups/watch/` (W1–W10, D1). Recommended path: Option B (A first, then the backup mic). Effort is for one developer working with Claude; battery numbers are estimates until measured.

Priority: **P1** = first Watch release, **P2** = next, **P3** = later or only if testing shows value.

**watchOS rules that shape this list**
- The Watch mic starts only from a tap while the app is open. It can keep recording in the background after that.
- After a call or Siri interrupts it, it can't restart on its own; the user must tap again.
- No reliable live streaming to iPhone in the background. Audio is sent as files over WatchConnectivity (about 11 MB per hour at speech quality).
- iPhone keeps doing transcription, speaker ID, summaries and Ask. The Watch records, shows and controls.

### Option A: remote and glance (P1, about 2 weeks total)
| Item | Priority | Effort | Notes |
|---|---|---|---|
| watchOS target and shared code | P1 | 2 days | watchOS 27 app in `project.yml`, reuse `OpenMicCore` types (`MicChoice`, `ListeningSupervisor.State`). |
| iPhone ↔ Watch link | P1 | 2 days | `WCSession`: status via application context, commands (pause, resume, switch mic) via messages, a queue when out of reach. |
| Main screen (W2) | P1 | 1 day | Status, timer, mic name in grey, Pause in the glass toolbar, matching the iPhone listening bar. |
| Press and hold: Pause and mic choice (W3) | P1 | 0.5 day | Same flyout as iPhone: Pause, iPhone, AirPods. |
| Complications (W1) | P1 | 1.5 days | WidgetKit corner gauge and rectangular "Listening · 2h 12m · iPhone"; refresh from the app group on state change. |
| Control Center control (W7) | P1 | 0.5 day | Reuse `MicControlIntent` / App Intents for pause and resume. |
| To-dos › Mine (W6) | P1 | 1.5 days | Open items with complete, haptic and Undo; syncs back to iPhone (and Reminders if on). |
| Flag this moment (Harvey's idea, 2026-12-06; **built**, placement is a Settings choice, default Double Tap only) | P1 | 2 days | One tap on the Watch (main screen button, complication, Control Center, or Double Tap gesture) marks that something important was just said. iPhone bookmarks the last ~45 s (adjustable 30–60 s) plus the next ~15 s, highlights those transcript lines, lifts them into the summary's key points, suggests a to-do from them, and Ask can filter "flagged". Works offline: the Watch stores the timestamp and syncs it later. A short haptic confirms. |
| Quick Ask by voice (W4, W5) | P2 | 2 days | Watch dictation on device, send text only to iPhone, return a short answer with its source and "Open on iPhone". |
| Smart Stack widget (W7) | P2 | 0.5 day | Relevance-ranked while listening; shows next to-do. |
| Gap alert on wrist | P2 | 0.5 day | Mirror the iPhone "Listening stopped" notification with a tap to resume on iPhone. |
| Double-tap / wrist gesture to pause | P3 | 0.5 day | Primary action on the main screen. |
| Today glance (conversations, talk time) | P3 | 1 day | Read-only version of the iPhone Today tiles. |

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
- Which Watch models to support (watchOS 27 dropped older ones).
- Whether the Watch app ships in the same TestFlight build as iPhone or later.
- Whether "Record on Watch" should also be offered for in-person moments when the phone is in another room on purpose.
