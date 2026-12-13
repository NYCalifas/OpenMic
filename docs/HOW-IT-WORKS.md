# How OpenMic works

Reference for what the app does, how each part works, and why it was built that way. Updated 2026-12-06. Keep this file current in the same PR as any behavior change (see [CLAUDE.md](../CLAUDE.md)).

- **Timeline:** [docs/timeline/timeline.svg](timeline/timeline.svg) (source: `timeline/timeline.json`)
- **Architecture diagram:** [docs/architecture/architecture.svg](architecture/architecture.svg) (source: `architecture/architecture.json`)
- **Technical detail:** [ARCHITECTURE.md](ARCHITECTURE.md) · **Decisions:** [DECISIONS.md](DECISIONS.md) · **Later:** [BACKLOG.md](BACKLOG.md) · **Releases:** [RELEASING.md](RELEASING.md)

![Architecture](architecture/architecture.svg)

## 1. What OpenMic is
- An iPhone app that listens all day in the background, transcribes conversations, labels who spoke, summarizes each conversation, extracts to-dos per speaker, and answers questions about past conversations ("Ask").
- Devices: iPhone 15 Pro or newer (Apple Intelligence), including iPhone Duo. Apple Watch companion (Series 9+ for Double Tap).
- Rollout: Harvey tests on TestFlight first; commercial launch later if it proves useful.
- App icon: a glass transcript card with the coral waveform in front (option D, chosen 2026-12-09). It's a layered Icon Composer file, `App/Resources/AppIcon.icon`: a coral-to-magenta background, a Card group (card + text lines) and a Wave group (pill + bars). iOS adds the Liquid Glass and draws Default, Dark, Tinted and Clear from it. The bars have a dark fill in Tinted and Clear (Harvey 2026-12-09) so the wave stays visible. Edit it in Icon Composer (Xcode › Open Developer Tool), not by hand. Mockups: `OpenMic-mockups/icon/`.

## 2. Core principles
- **Hybrid, privacy first.** Audio never leaves the iPhone. All speech, speaker and search models run on device. A cloud language model (Apple Private Cloud Compute) is planned as opt-in, text only, but is **not enabled yet**: it needs Apple's managed entitlement, so everything runs on device for now.
- **Low cost.** Apple's built-in models cost nothing per use, so personal testing costs only the $99/yr developer membership.
- **The transcript is the source of truth.** Summaries, key points and to-dos link back to the lines they came from. Editing a line or a speaker lets "Update summary" regenerate without losing pins, edits or to-do state.
- **Choices in Settings.** Where Harvey liked several designs, users pick (with preview images) rather than getting one fixed behavior.
- **Apple HIG and Liquid Glass.** Glass on controls, navigation and badges; solid cards for content.

## 3. Capture and listening
| Step | How it works | Why |
|---|---|---|
| Microphone | `AVAudioEngine`, `.playAndRecord`. Bottom iPhone mic by default; AirPods selectable from the listening bar, Live Activity or Control Center. Falls back to the iPhone mic if AirPods disconnect. | One tap to switch; AirPods hear the wearer best. |
| Voice activity detection | Energy-based VAD (OpenMicCore `EnergyVAD`), 16 kHz mono, 0.5 s pre-roll so first words aren't clipped. | Skips silence to save battery and storage. |
| Speech check (typing and noise) | Before a clip is transcribed, Apple's built-in sound classifier (SoundAnalysis `SNClassifySoundRequest` `.version1`, on device; `SoundAnalysisSpeechCheck`) scores each 1 s window (50% overlap) for speech (speech, whispering, shout, babble…) and typing (typing, typewriter, keyboard). A clip with no window at speech ≥ 0.3 is skipped and its audio deleted (core `SpeechPresence.isNonSpeech`). If the classifier gives no result, the clip is kept. | The energy VAD only hears loudness, so keyboard typing opened clips and the recognizer made up "Thank you, thank you" (reported 2026-12-12). Runs once per clip after capture, so listening costs no extra battery. |
| Clips | Crash-safe ADTS AAC (24 kbps), saved every 60 s, file-protected, excluded from backup. Orphaned clips are recovered at launch. | Nothing lost if iOS closes the app. |
| Conversations | Clips separated by less than 2 min of silence join one conversation. Very short, empty ones are dropped. | Natural conversation boundaries. |
| Recovery | `ListeningSupervisor` state machine: calls, Siri, route changes, media resets. Auto-resume checks every 5 s; asks for a tap after 30 min. | iOS only starts the mic in the foreground, so every pause path ends in a tap or auto-resume. |
| Gap markers | "Paused 2:14–2:31 PM (Phone call / AirPods disconnected / Mic muted / Another app)". A "Listening stopped" notification fires after 3 min with no heartbeat. | The user always knows what wasn't recorded. |
| Battery test | Settings › Battery test results logs battery, uptime, thermal state and interruptions every 15 min; CSV export. Goal ≤ 20% per 12 h, ≥ 95% uptime. | Phase 0 proof that all-day listening is viable. |
| App health (MetricKit) | Settings › Battery › App health. `MetricKitCollector` subscribes to `MXMetricManager` at launch (after first unlock) and also reads past payloads. Daily metrics: foreground/background exits by reason, CPU time, peak memory, background audio time. Diagnostics on next launch: crashes, hangs, CPU and disk-write exceptions, slow launches. Summary in core `HealthLog` (60 days, 300 events) at App Support/Diagnostics/app-health.json, newest 40 raw payloads beside it; Share exports CSV + JSON. | Shows when and why iOS stops OpenMic in the background, which TestFlight crash reports miss. Used to diagnose before fixing (iPhone 15 Pro audit 2026-12-09). |

## 4. Transcription
- **Engine (Settings › Transcription engine, `transcriptionEngine`):** one choice for new conversations and Re-transcribe, so the two can be compared on the same audio.
    - **Apple (default):** `SpeechAnalyzer` / `SpeechTranscriber`, on device, no cost, model managed by iOS.
    - **Whisper large-v3 turbo:** `openai_whisper-large-v3-v20240930_turbo_632MB` run by WhisperKit (MIT) on the Neural Engine. Downloaded once on first pick (about 632 MB, Wi-Fi only, `Application Support/WhisperModels`, excluded from backup; `WhisperModelStore`). Supported on A17 Pro (iPhone 15 Pro) and newer. Loaded on first use, unloaded after 2 idle minutes. Hints go in as Whisper's prompt (core `WhisperText.prompt`); special tokens and "[BLANK_AUDIO]" markers are stripped (`WhisperText.clean`). Language is detected; VAD chunking skips silence.
    - `EngineSwitchingTranscriptionService` sends each job to the chosen engine. Whisper runs only once downloaded (core `TranscriptionEngine.resolve`); if it fails, Apple transcribes instead. The engine used is saved on the conversation (`transcriptionEngineRaw`).
- **Re-transcribe** (`ConversationProcessor.retranscribe`): needs the conversation's audio (Delete audio after 7 days or longer).
    - Ask from ••• › Re-transcribe with … (one) or Settings › Re-transcribe › Start (all with audio). It's queued (`retranscribeRequestedAt`) and runs newest first only while charging: after the normal processing queue, when a background processing task runs, when the charger is plugged in with the app open, or when the app opens on the charger. New audio always goes first: the queue runs outside the new-audio run and waits between conversations while new conversations are processed.
    - Transcribes the kept clips in ≤10-min windows with the current engine, then merges (core `Retranscription.merge`): lines the user edited stay word for word and new lines over them are dropped; each new line takes the speaker of the old line it overlaps most (or the nearest within 1.5 s), so names stay. If the old transcript had no speakers, speaker labeling runs. Then cleanup, summary (pins and to-dos kept) and Ask indexing are redone.
    - A conversation stays queued until its summary is redone. Once the new lines are saved it is marked `retranscribeFinishPending`, so if the app closes during cleanup or the summary, the next run finishes those steps without transcribing again. Cancelling one in that state sends it to "Redo older conversations".
    - **Progress** (core `ReprocessProgress`): Settings shows "Conversation 1 of 30", the step (Listening again · part n of m, Finding speakers, Cleaning up the transcript · part n of m, Rewriting the summary) and a percentage weighted by step (45 / 5 / 35 / 15). It stays below 100% until the conversation is done; "29 more after this one" counts the rest. "Redo older conversations" shows its step the same way, skips conversations waiting for Re-transcribe, and Re-transcribe skips the one Redo is on.
    - The previous transcript is saved (core `RetranscribeUndo`, `previousTranscript`) and **Undo** puts it back and re-summarizes. The conversation shows an engine tag ("Whisper ✓") with Undo, a progress bar while it runs, or "Waiting for the charger" with Cancel.
- **Continuous transcription:** a conversation's clips are joined into windows of up to 10 min and transcribed in one pass (`transcribe(samples:vocabulary:)`), so sentences aren't cut at clip edges. Core `ClipTimeline` maps times back to the wall clock. Hints = learned words, People names and meeting attendees. If a window fails, it falls back to clip by clip (3 attempts each).
- **Made-up lines from noise** (core `NonSpeechFilter`, both engines, new conversations and Re-transcribe): recognizers invent stock phrases from typing or silence ("Thank you.", "you", "Thanks for watching!"). A line made only of a stock phrase (alone or repeated) is kept only if the speech check heard speech at that time (±0.5 s). Caption outros ("thanks for watching", "subtitles by…") are always dropped. With no classifier result, only loops (the same "thank you"-type phrase three or more times, in one line or back to back with ≤ 2 s between) are dropped. Whisper segments are also dropped by OpenAI's rule: no-speech probability ≥ 0.8, or > 0.6 with average log-probability < −1 (`WhisperText.isLikelyNoise`).
    - Older transcripts are cleaned once at the next processing run (`removeNoiseLinesOnce`, flag `noiseCleanup.v1`): loops and outros only, using the heard text; lines the user edited are skipped.
- **Learned words:** a word corrected twice becomes a transcription hint (contextual strings). Managed in Settings.
- **Paragraphs view (default):** back-to-back segments from the same speaker are joined into one paragraph (core `TranscriptParagraphs.group`). A new paragraph starts when the speaker changes, after a pause over 10 s, once a paragraph spans 60 s, and at listening gaps. A Paragraphs | Lines switch above the transcript is saved in Settings (`transcriptStyle`).
- **Play a line** (off by default: it appears only after Settings › Privacy › Delete audio after is set to 7 days or longer; with Right away, Play, the swipe and the hint are hidden, even while audio is held 24 h for voice learning): tap a sentence in Paragraphs view (it highlights and plays from there), or swipe right on a line in Lines view. A floating player (`TranscriptPlayer`, `AVAudioPlayer` over the on-device clips; core `PlaybackPlan`) highlights and scrolls to the line being played and has pause, speaker and time, progress, 1x / 1.5x / 2x and close. It stops at the end of the paragraph unless Keep Playing is on. Listening pauses while it plays. Play only appears when that line's audio is still kept.
    - Each sentence is still its own segment. Tap it to play from there. Touch and hold it (0.4 s) to highlight it and open the iOS edit menu at the thumb (`UIEditMenuInteraction`): Edit Line / Copy / Revert / Said by…. **Said by…** is always offered (2026-12-13): the conversation's other speakers, You, People not yet in it, and Someone New…; giving one sentence to someone else splits its paragraph there (paragraphs group by speaker), teaches that voice, and shows an Undo toast. With no audio kept, a tap opens that menu instead. The touched sentence is found from where the text was drawn (`SentenceHitRenderer`), so no pop-up repeats it. A summary jump scrolls to the paragraph and highlights only the source sentences. Tapping the speaker name reassigns the whole paragraph or renames the speaker. Watch flag markers sit above the paragraph that holds the flagged line.
- **Performance:** the transcript view builds a `TranscriptSnapshot` once per update (order, speaker keys, pauses before lines, paragraphs) instead of per line, so long conversations open fast. Transcription saves at most every 15 s while a conversation processes, so lists don't reload after every clip.
- Live mode transcribes about 2 min after a conversation; Battery saver defers to charging (`BGProcessingTask`).
- **Processing queue** (core `ProcessingQueue`): one conversation at a time, oldest first. All of its clips are transcribed, then speakers are labeled and it is summarized; conversations that arrive mid-run join the end of the line.
    - Today card: "Processing 2 of 4" with a progress bar and "Now: Yesterday 2:35 PM · transcribing"; when idle, "N conversations waiting" plus the failed count. Today cards and Library rows show Now / Next / Waiting · 4th badges.
    - **Try Again:** failed clips are kept (`PendingAudio.failedAt`), not dropped. They retry automatically while charging, at most once an hour. Older failures re-queue any audio still on disk, or re-summarize if a transcript exists.
    - **No stuck "Waiting":** a conversation only finishes when it's closed in memory, so one left open when the app quit used to stay Waiting forever. Each queue run now releases orphans: a pending conversation that isn't the open one and has no queued clips moves on to transcribed (or failed, if only failed clips remain).

### Transcript cleanup (after speaker labels, before the summary)
- The on-device language model reads windows of about 250 words plus 3 lines of context and fixes recognition errors.
- Guardrails in core `TranscriptCleanup.accept`: **Light** allows only removals (fillers, repeats); **Smart** (default) allows up to 35% word edits and no new numbers. **As heard** turns cleanup off. Setting: Settings › Transcripts.
- What was heard is kept (`originalText`); cleaned lines show "Cleaned up" with **Restore What Was Heard** (`keepAsHeard`).

## 5. Speakers: who said what
- **Diarization:** FluidAudio (Core ML) splits a conversation into Speaker 1, 2, … in 10-min windows and matches voices across windows (about 40 MB memory regardless of length). A window with no clear speech is skipped, not treated as a failure.
- **Your voice ("Me"):** Settings › Your Voice records a 30 s reading. Matches at cosine ≥ 0.72 are labeled "Me"; ≥ 0.82 also refine the profile. Stored only on the iPhone, no backup.
- **Other people (off by default):** naming a speaker offers "Remember [name]'s voice", saved only after the checkbox "I confirm [name] agreed to be recognized". The OK is asked once per person and kept on their People profile (core `Person.voiceConsentAt`, with the date); the voiceprint (`KnownVoice`) stays in its own store, linked by `personID`, and is learned quietly once there is enough speech. Forget withdraws the OK; removing a person deletes their voice. ≥ 0.72 labels automatically; 0.62–0.72 shows "Maya?" (not used in summaries until confirmed). Forget anyone in Remembered Voices.
- **Use voice to learn who's speaking** (off by default): holds audio 24 h so "This is me" / "Remember voice" can learn, then deletes it.
- **When voices can't be separated:** the conversation records why (core `SpeakerIssue`: models unavailable, failed, no audio, no distinct voices). Its audio is held 24 h, and the People row always shows the reason with **Find Speakers Again**. "Audio deleted" is shown only when the clip files are really gone; kept audio that couldn't be read counts as a failure that can be retried. Every paragraph and line has a name menu (unlabeled ones read "Unknown ▾") to give lines to You, a person, or Someone New (opens Who Is This?).
- **Lines with two voices are cut** (2026-12-13, core `LineSplit`): recognizers return long lines, and a line used to get one speaker by most overlap, so a short reply vanished into the other speaker's paragraph. Both engines now return word times (Apple `.audioTimeRange` runs, WhisperKit `wordTimestamps`), saved on each line (`TranscriptSegment.wordTimesData`). When speakers are found, each word gets the turn it overlaps; runs under 2 words or 0.8 s join their neighbour, and a line is cut only when 2+ runs remain and the words add up to the line's text. Edited or cleaned lines, and older lines without word times, stay whole.
- **Unknown lines are decided by voice:** lines the split didn't cover are grouped into spans (core `VoiceByLine`); each span's audio is sampled and labeled only on a strong match (≥ 0.72). No guessing from position: no match stays Unknown.
- **Tagging teaches voices:** after Unknown ▾, Who said this, or Said by…, the app learns from that line's audio. "Me" refines your profile; a remembered person (with consent) is refined; for someone new, Who Is This? opens once with Remember voice pre-ticked, and the consent checkbox is still required. With no audio held, recognition off, or too little clear speech from that person (under about 3 s), a one-time note says which; after too little speech, naming more of their lines retries (consent already given).
- **Naming relabels the rest by voice:** after you name a speaker or tag a line, the rest of that conversation is checked against that voice. Other unnamed speakers and Unknown spans take the name only on a strong match (≥ 0.72) that is closer to that person than to anyone else named. Changed lines flash yellow about 2 s and a toast offers **Undo** ("Also labeled N lines as Maya by voice"). Needs the audio to still be held; never by position. **Voice match** (Settings › Learning Voices) sets the bar: Stricter 0.80, Balanced 0.72 (default), More matches 0.66 (core `VoiceMatchLevel`).
- Why: speaker attribution is core (to-dos per person), but biometric laws (Illinois BIPA, Texas, Washington) require consent for other people's voiceprints.

## 6. Summaries and conversation types
- Apple Foundation Models, **on device only for now** (Settings › Intelligence shows "Summaries & answers: On device"; the PCC switch is hidden until Apple grants the `com.apple.developer.private-cloud-compute` entitlement, and onboarding has no Summaries step), with guided generation into typed structs.
- **Long conversations:** summarized in passes of about 1,500 words (the on-device model has a 4K-token context), cut on whole lines, each carrying a "story so far"; on overflow it retries with smaller slices, then combines.
- **One request at a time, with a time limit** (`ModelGate`): summaries, cleanup, checks, meeting cues and Ask take turns on the model, and background work waits 30 s after launch. Each request has a deadline (`ModelGate.withDeadline`: 3 min background, 90 s Ask); a request that runs out is cancelled and the next one goes, so one stuck request can't stall everything (bug 2026-12-13). After a timeout, background work pauses 2 min so abandoned requests drain instead of piling up (the iPhone log showed hundreds of OpenMic requests in flight at once). A failed redo keeps the old summary and title.
- **Checked against the transcript:** each cited statement is checked against its source lines (core `SummaryCheck`); wrong ones are fixed or dropped, never more than half. The summary shows "Checked against transcript · N fixed". Toggle and "Redo older conversations" in Settings › Transcripts.
- **Generates:** title, summary, key points, to-dos (owner, due date, tag), topics.
- **To-do rules:** to-dos and promises only for real commitments ("I'll…", "I need to…", "let's…"), accepted requests and concrete errands. Not for wishes, ideas, "maybe someday", descriptions of what's happening now, or TV, music and video lines.
- **Format A** (default): one idea per line, blank line between topics, bold label with bullets for 2+ related points. Any list of 3+ items becomes bullets in code, not just the prompt. Summaries say "you", never the owner's name.
- **Conversation types:** a calendar event (opt-in) first; then a meeting found in the transcript (below); then a score from length near 15/30/60 min, speaker count, meeting phrases and place.
  - *Meeting* → standard minutes: when/where, attendees, purpose, discussion, decisions, action items (owner + due), open questions, next meeting.
  - *Everyday* → "the Gist": gist, worth remembering, promises, follow up.
  - Tap the type badge to switch; the summary is rewritten and pins/edits are kept.
- **Outcomes card** (2026-12-12): its own section under the summary with Decisions, Action items (owner + due date when said, else Unassigned) and Follow-ups. Always on meetings (when there's anything to show); on everyday chats only with a clear commitment (named owner or date, not idea-like), core `OutcomesCard`. The model is asked for decision phrasing ("so we're agreed", "let's go with", "the decision is", "we're not doing") and follow-ups ("let's follow up on…").
- **Sure vs. unsure action items** (core `TaskConfidence`): commitment words in the cited lines ("I'll…", "can you…", "let's…", "someone needs to…", "by Friday") or a due date → straight to To-dos. Otherwise `needsReview`: shown with a Check tag, kept out of Mine/Others and Reminders, listed in Review To-dos (Keep / It's mine / Assign… / Not a to-do). Re-summarizing never moves a to-do that was already in To-dos back to review.

### Finding unscheduled meetings (2026-12-12)
- Runs after speaker labels and cleanup, before the summary (`ConversationProcessor.findMeetings`, core `MeetingBoundaryDetector`). Uses only the transcript (times, speakers, words), so it works on older conversations whose audio is gone. Skipped when a calendar event covers the conversation or you set its type yourself.
- **Cues:** core `MeetingCueLexicon` hint phrases, matched loosely (apostrophes and case ignored, up to 3 extra words in between). Weights: strong 2, medium 1, weak 0.5; different hints in one line add up (max 3). The on-device model reads the likely spots (the first and last 20 lines, ±4 lines around hints and after 45 s pauses; at most 240 lines, ~900 words per request) and marks start / late / near-end / end by meaning: +0.5 when it agrees with a hint, 1.5 alone.
- **Start (Balanced):** 2.5 points of start cues within 3 min, plus 2+ speakers with 4+ changes of speaker in 2 min (Fewer: 3.5 points, 6 changes; More: 1.5, 3). Without speaker labels it needs 1 point more. "Sorry I'm late" alone moves the start back to where the talk began (≤ 10 min, no 3-min pause).
- **End:** closing-cue points ≥ 2 (Fewer 3) within 3 min, end cues ×1.5 within 5 min of a typical length, near-end cues ("I have to drop", scheduling) +1. Then quiet ≥ 45 s, or a new meeting's start cues (back-to-back). Closing words followed by 3 more minutes of discussion were a false alarm. No closing: quiet ≥ 3 min, or new greetings with mostly new voices (or near a typical length). Meetings shorter than 5 min are ignored.
- **Confidence:** clear start and closing (with speaker labels) = high → split into its own conversation (core `MeetingSplitPlan`; chat under 8 words stays with the meeting; the biggest meeting piece keeps the original record, so its pins, edits and to-dos stay; audio clips go with the piece their middle falls in). Otherwise low → a "Meeting inside" row with Split.
- **Pauses:** a meeting still open at the end of a conversation (no closing words) is joined with the next conversation when the gap is under the "no closing words" quiet and the next part doesn't open its own meeting (core `MeetingJoin`).
- **Calls:** OpenMic hears calls the way you do in the room (laptop or speakerphone near the iPhone); it doesn't capture call audio, and iOS pauses listening during iPhone calls.
- **Older conversations:** Settings › Meetings › Check older conversations, oldest first (so a split meeting joins up), then re-summarizes each with the Outcomes card. Marked with `meetingCheckedAt`.
- If Apple Intelligence is off, downloading or busy, the banner says why and the conversation is summarized automatically later.

### "Meeting:" titles (2026-12-12)
- After every summary, core `MeetingTitle.titled` adds "Meeting: " to the title for a sure meeting (core `MeetingTitle.isSureMeeting`: type Meeting and a calendar event, your own choice or split, or a detected span with high confidence) and removes it otherwise. "Probably a meeting" (unclear end) and the length/speaker guess stay unprefixed. It never doubles the prefix and also cleans "meeting -" variants the model may write.
- Older conversations are renamed once per launch in `upgradeLegacySummaries` (string check only, no model run).
- Changing the type from the badge or tapping Not a Meeting re-summarizes, so the prefix follows the type.
- Emailed minutes use the calendar title or the title without the prefix, so the subject reads "Minutes: Launch planning".

### Email meeting minutes (phase 1)
- Core `MinutesEmail` builds standard minutes (when/where, attendees, purpose, discussion, decisions, action items with owner and due date, open questions, next meeting) as plain text and HTML, with "you" replaced by your first name.
- **✉︎ on a meeting** opens the iOS Mail compose sheet (`MFMailComposeViewController`), or a `mailto:` link if Mail isn't set up. You always review and tap Send; iOS doesn't let apps send mail silently.
- **"Minutes ready" notification** (Send / Review First / Not Now), once per meeting. It needs a work email and, by default, fires only for meetings matched to your calendar. Send and Review First open the minutes review sheet.
- Settings › Meeting Minutes: work email, Ask / Never, only calendar meetings, and what to include. After sending, the meeting shows "Minutes emailed · time".
- No server is involved. Phase 2 auto-send needs a sender service or Microsoft 365/Gmail sign-in plus a privacy review (see BACKLOG).

## 7. Ask (recall)
- Each conversation is split into ~180-word speaker-labeled chunks plus summary, key-point and to-do chunks, embedded on device with a bundled **MiniLM** sentence model (all-MiniLM-L6-v2, Apache-2.0, Core ML with int8 weights, about 23 MB, 384 dimensions; text longer than 128 tokens is embedded in overlapping windows and averaged) and stored as compact int8 vectors with keywords. Core `WordPieceTokenizer` prepares the text. If the model is missing, Apple's `NLEmbedding` is the fallback.
- A question is parsed for dates ("last Tuesday", "in March", "2 weeks ago"), people and places, then ranked: 70% meaning + 30% keywords, top 6 passages. Counts, to-dos, people and talk time use direct lookups over all data.
- Foundation Models writes the answer with citations to the source lines; follow-ups keep context.
- **People and outcomes:** when a question names people, Ask searches only conversations that include all of them. Outcome, decision and recap questions ("what came out of…") put the conversation's summary first; if it isn't summarized yet, the scope line says "not summarized yet".
- **No answer found:** the model is told to say "I couldn't find" rather than guess. If the answer cites no passages, they're shown as **Closest matches**, and a blank answer is replaced with a message. Renaming a speaker re-indexes that conversation so names stay searchable.
- **Speak to ask:** on-device dictation, sends after a pause (Fast 1 s default / Normal 1.5 s / Relaxed 2.5 s); background listening pauses meanwhile.
- **Suggestions:** built on device from the last 7 days (people, open to-dos, places, topics); layouts A Smarter list (default), B Grouped rows, C By recent conversation.
- **Match by meaning:** paraphrases match ("what did we decide about the launch?" finds "we agreed to ship the beta on Friday"). Passages indexed by an older model are re-embedded once, in the background, at launch. Apple's `NLEmbedding` fails to load on iOS 27, which is why the model is bundled.
- **Keyboard:** closes after a question is sent so the answer is easy to read (Harvey 2026-12-08: keep it that way).

## 8. To-dos, Today and Library
- **To-dos tab (layout A):** three tabs, **Mine · Others · Done**. Every to-do is in exactly one tab, grouped by date (Overdue, Today, Tomorrow, Next 7 Days, Later, No Date). Snoozed to-dos stay in their tab under the snooze date; tab counts follow the tag filter (Work/Personal/Follow-up/Errand). Reminders-style completion with Undo.
- **Owners and review:** raw labels like "Speaker 2" or "Unknown" show as **Unassigned**. The owner picker lists Me, your People, Unassigned and Add Person…; a raw "You" counts as Me.
- **Review To-dos:** a yellow "N to-dos to review" card opens a sheet listing open to-dos with no owner, that sound like ideas, or that OpenMic wasn't sure of (Check, with Keep) (core `TaskQuality.isVague`: "maybe", "someday", "try out", "explore", "think about" → "Sounds like an idea, not a task"). Each has It's mine, Assign… and Not a to-do (also swipe and long-press in the list).
- **Not a to-do** deletes the item (with Undo) and remembers its text in a dismissed list (last 200, cleared by "Delete everything"). New action items with ≥ 0.6 word overlap (Jaccard on content words) with a dismissed one are skipped.
- **People** (Add Person, or Settings › Other People › People): name, relationship (Spouse, Partner, Family, Friend, Coworker, Other) and an optional label such as "Wife". Stored on device (`PeopleBook`), no voice data. "Offer to recognize their voice" only pre-turns on Remember voice in Who Is This?; the consent checkbox is still required. A coworker who owns a to-do counts as work context for the Work tag. Removed by "Delete everything".
- **Reminders sync** (opt-in): your to-dos go to an "OpenMic" list; completion syncs both ways.
- **Today tiles:** Conversations today, Talk time (Insights: 7/30-day chart, people, places, all-time), My open to-dos.
- **Retention:** "Delete transcripts after" 7 d / 30 d (default) / 1 y / Never. Old transcripts are removed but summaries, key points and to-dos stay searchable.

## 9. Places
- Opt-in, low power: visit monitoring plus one-shot fixes, names from reverse geocoding, all on device.
- One pin per place within ~100 m. Names: your custom name, then Home/Work inferred after 4+ visits, then Gym from the place name, then the point of interest or address.
- Map clusters when zoomed out; filters (Today/Week/Month/All, person); Map/List toggle; merge, split, area size.

## 10. Apple Watch companion (Options A and B)
- Status and timer, Pause, mic switch, To-dos › Mine, voice Ask, complications. Talks to the iPhone over WatchConnectivity; the iPhone does all processing.
- **Flag this moment:** Double Tap (default; top-right or center button as Settings choices) saves 45 s before and 15 s after. The iPhone highlights those lines, adds a flagged key point, suggests a to-do and lets Ask filter "flagged".
- **Backup mic (Option B):** when the iPhone stops listening (a call, another app took the mic, iOS closed OpenMic, or out of range), the Watch offers "Record on Watch". It records 60 s clips and sends them to the iPhone, which transcribes and labels them like its own. One source per moment: a Watch clip is used only when the iPhone wasn't listening or heard no speech then. Watch lines show a "Watch" label; the Watch stops when the iPhone listens again; up to 2 h of unsent audio is kept on the Watch.
- watchOS limits: the Watch mic starts only from a tap, can't auto-resume after a call (tap Continue), and can't stream in the background (clips are sent as files).
- Not built yet: a Watch Control Center control, a Smart Stack widget and a Today glance (see BACKLOG).

## 11. Settings and privacy
### Launch and setup
- **Waits for the first unlock.** After an iPhone restart, Places (visit monitoring) can wake OpenMic before the first unlock, while iOS keeps app files and settings locked. The app session (database, settings, coordinator) is created only once protected data is available, so setup isn't shown again and a locked database is never mistaken for a broken one. A truly broken database is set aside together with its `-wal`/`-shm` journal files.
- **Recovers set-aside data.** At launch, `StoreRecovery` looks for `default.corrupt-*.store` files that older builds set aside and copies back conversations (with transcript segments, search chunks, to-dos and places), audio still waiting to be transcribed, and listening gaps. It runs once per file on a temporary copy (the set-aside file is never deleted), skips IDs that already exist, removes duplicate conversations made from leftover audio, and runs before unclaimed audio becomes new conversations. Changes made shortly before such a restart may be missing because older builds left the `-wal` journal behind.
- **Stays responsive.** Diarization audio loading and search embeddings run off the main thread; the legacy-summary upgrade runs once per launch; Reminders changes are pulled at most every 5 minutes.
- **Setup permission steps show the real state.** Each step shows Allowed (Places also says While Using or Always), Turned off with Open Settings, or a button to turn it on, and refreshes after you return from the Settings app. iOS shows each permission prompt only once per app, so already-granted permissions just show Allowed. Settings › Location shows Always / While Using / Off in iOS Settings / Not asked yet. Calendar isn't a setup step; it's asked when you turn on Settings › Meeting Minutes.

### Testing: "processing finished" notifications (2026-12-12)
- Settings › **Testing** › **Notify when processing finishes** (on by default while in TestFlight). One local notification per run, from `ProcessingNotifier`; the text and rules are core `ProcessingNotice`.
- Jobs: new conversations (transcribe, speakers, cleanup, meetings, summary), Re-transcribe, Redo older conversations, Update older summaries, Check older conversations (meetings). Example: "Processing finished · 44 of 44 conversations have completed processing." Failures are counted ("1 couldn't be processed"); a run that stops early says "paused" with how many are done. The conversation still being recorded isn't counted.
- **Notify for:** Runs of 3 or more (default), Every run, or Only runs I start. Runs started by hand always notify. Each job replaces its own previous banner.
- **Tap** opens a **What's this?** sheet (definition, result, Settings path, Open Setting, Notification settings). **Press and hold** offers **What's this?** and **Open Setting**, which opens Settings at that section (Meetings opens Settings › Meetings).

### Data
| Data | Where | Kept |
|---|---|---|
| Audio clips | iPhone only, file-protected, no backup | Settings › Privacy › **Delete audio after**: Right away, 7 days, 30 days, 1 year or Never (core `AudioRetention`; replaces the Keep audio switch, and an old "Keep audio on" becomes Never). Audio never outlives its transcript; voice learning keeps it at least 24 h |
| Transcripts | SwiftData on device | Per "Delete transcripts after" |
| Summaries, to-dos, index | SwiftData on device | Kept after transcripts are removed |
| Voice profiles | App Support, no backup | Until deleted (per person or all) |
| Whisper model (if chosen) | App Support, no backup, about 632 MB | Until Delete Whisper Model or app removal |
| Transcript before last Re-transcribe | SwiftData on device | Until Undo, the next Re-transcribe, or the transcript is deleted |
| People list | On device (UserDefaults `peopleBook`), no voice data | Until deleted or "Delete everything" |
| Location | On device, opt-in | With the conversation |
| Cloud AI | Not enabled yet (planned: PCC, opt-in, text only) | Nothing leaves the iPhone today |
| Emailed minutes | Your Mail app, only when you tap Send | In your mailbox |
| Consent record | UserDefaults (version + date) | Until the app is deleted |

## 12. Build, test and release
- Code: `Packages/OpenMicCore` (pure Swift logic, tested on Linux in CI) + app targets generated by XcodeGen (`project.yml`): iPhone app, widgets/Live Activity, Watch app and Watch widgets.
- CI: Core tests, SwiftLint, iOS build (best effort until GitHub has Xcode 27), docs check.
- Release: `make testflight` on the Mac, build number = UTC timestamp, upload with the App Store Connect API key, dSYMs kept per build. See [RELEASING.md](RELEASING.md).
- Feedback loop: Harvey tests on TestFlight → items batched into a feedback PR → new build.
