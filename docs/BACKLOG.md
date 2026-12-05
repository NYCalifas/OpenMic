# Backlog

Ideas and decisions parked for later. Move an item into a PR when it's picked up.

## Design
- **Layered Liquid Glass app icon.** Build a layered version of the current waveform icon in Apple's Icon Composer (`.icon`), with separate background, glow and bars layers, plus light, dark and tinted appearances. The current flat 1024 px icon stays until then. Harvey approved the current icon on 2026-12-05.

## Places
- **Folded iPhone Duo polish.** On the folded screen, the filter chips sit too close to the status bar, and the location button covers a map pin. Fix the top padding and the button position.

## Ask
- **Smarter Ask: matching by meaning.** On iOS 27.2, `NLEmbedding.sentenceEmbedding` returns nil, so Ask currently matches on words only (the keyword fallback added in build 8). Switch the embedder to `NLContextualEmbedding` (on device) so paraphrases match. Chunks stored without a vector get one automatically once the embedder works (`upgradeLegacySummaries`).
- **Keyboard after sending.** It currently closes after a question so the answer is easy to read. Harvey is testing how this feels. Revisit keeping it open for follow-up questions.

## Capture
- **Share into OpenMic (approved by Harvey 2026-12-05, not started).** Phone and FaceTime calls pause OpenMic, so the call itself isn't captured. iOS can record calls itself, saving the recording and transcript to Apple Notes.
  - A Share extension imports those call recordings, and any other audio file (Voice Memos, Files).
  - OpenMic transcribes and labels speakers on device, the same as live capture.
  - The recording goes on the timeline at the call's time and fills in the matching "Paused (call)" gap marker.
  - Optional: a Shortcuts action, "Add recording to OpenMic".
  - Open questions:
    - Read the call's start time from the file's metadata or creation date, or ask the user.
    - The other caller's consent: Apple's call recording already announces itself to everyone on the call.
