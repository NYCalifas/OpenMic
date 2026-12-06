# Backlog

Ideas and decisions parked for later. Move an item into a PR when it's picked up.

## Release
- **Privacy policy and legal review of voiceprint consent before public launch.** Remembering other people's voices uses an in-app checkbox ("I confirm [name] agreed to be recognized") for personal testing. Before launch, get counsel to review it against biometric laws (Illinois BIPA, Texas CUBI, Washington), write the retention and deletion policy, and update the privacy policy and App Store privacy labels.

## Design
- **Layered Liquid Glass app icon.** Build a layered version of the current waveform icon in Apple's Icon Composer (`.icon`), with separate background, glow and bars layers, plus light, dark and tinted appearances. The current flat 1024 px icon stays until then. Harvey approved the current icon on 2026-12-05.

## Summaries
- **Topic headings (format B) for long conversations.** Format A (short paragraphs, a blank line between topics, bold label plus bullets for related points) shipped as the default on 2026-12-06. Harvey wants B, a bold heading per topic with a one-line takeaway and bullets, combined with A later when a conversation has enough substance to warrant separate sections. One idea: switch to headings automatically for long, multi-topic conversations (for example 3+ topic groups or 20+ minutes). Mockup: `OpenMic-mockups/summary-format/sum-B.png`.

- **Your name in shared minutes (Harvey said yes to the backlog 2026-12-06, not started).** On screen, summaries say "you". When minutes are shared or exported (Share), write the owner's first name (Settings › Your Voice) in place of "you" on their items and to-dos ("Harvey: Send the revised deck"), so they read correctly for others. Could be a Share option ("Use my name") rather than always on.
- **More conversation types.** Phone call and lecture or class formats (shown as "Coming later" in the type menu). Meeting minutes and the Gist shipped 2026-12-06.

## Places
- **Folded iPhone Duo polish.** On the folded screen, the filter chips sit too close to the status bar, and the location button covers a map pin. Fix the top padding and the button position.

## Ask
- **Smarter Ask: matching by meaning.** On iOS 27.2, `NLEmbedding.sentenceEmbedding` returns nil, so Ask currently matches on words only (the keyword fallback added in build 8). Switch the embedder to `NLContextualEmbedding` (on device) so paraphrases match. Chunks stored without a vector get one automatically once the embedder works (`upgradeLegacySummaries`).
- **Keyboard after sending.** It currently closes after a question so the answer is easy to read. Harvey is testing how this feels. Revisit keeping it open for follow-up questions.

## Capture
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
