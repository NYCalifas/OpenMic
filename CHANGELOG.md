# Changelog

All notable changes to this project are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versioning: [SemVer](https://semver.org/).

## [Unreleased]

### Added (next build)
- **The Lock Screen card stays while paused** (TestFlight 202612142311; Javier 2026-12-14: the card went away as soon as he tapped Pause). Pausing used to remove the Live Activity. Now it stays and turns orange:
  - **Paused** with an orange dot, and a timer showing how long you've been paused.
  - The iPhone / AirPods buttons stay (dimmed), so you can see and pick which mic Resume will use.
  - Pause becomes a green **Play** that resumes listening from the Lock Screen.
  - The Dynamic Island shows an orange pause sign and the paused time; its outline turns orange.
  - Swipe the card away to clear it. iOS removes it on its own after about 8 hours.
- **Ask understands follow-up questions** (TestFlight 202612130726; Javier 2026-12-13: "Who set up the next meeting?" then "What day?"). A short question like "What day?", "Where?" or "How long?" now continues the last question's topic. Before, only follow-ups with "it", "that", "he" or "what about…" did; "What day?" searched for just "what day" and usually got "I couldn't find that".
  - The on-device model rewrites the follow-up as a full question ("What day is the next meeting Juan set up?") and Ask searches with that. If the model is busy, the earlier question is added to the search instead.
  - The passages the last answer used are offered again, so the answer sees the same meeting. Dates, people and places from the earlier question carry over.
  - The last 3 questions and answers are kept short so they fit the smaller on-device model on iPhone 15 Pro.
  - A line under a follow-up shows **Following up on: next meeting · New topic**. Tap **New topic** if Ask guessed wrong: the question is asked again on its own.
  - **Settings › Ask › Follow-ups:** Smart, Smart show topic (default), or Off (every question stands alone).

### Fixed (next build)
- **Whisper misses far less talk in noisy places, and never drops a failed part** (TestFlight 202612300232; found in testing; affects new conversations and Re-transcribe, only with the Whisper engine). Words could go missing in two ways:
  - **Noisy stretches:** Whisper gets a list of names to spell (People, attendees, your corrections). In noise, that list could make it write nothing. OpenMic now listens again, without the names, to stretches where talking was heard but no text was written, up to 3 times. In very loud noise some words can still be missed.
  - **A part that fails:** long audio is transcribed in parts of up to 30 seconds. A part that failed was left out with no error. It is now tried again, and if it still fails, Apple's engine transcribes that audio instead.
  - Older conversations aren't changed. If the audio is still kept, use Re-transcribe to get the missing words.
- **A recording is no longer lost when Whisper is cut off part-way** (TestFlight 202612280227). If iOS stopped OpenMic's background time during a transcription, Whisper returned nothing instead of an error. That looked like silence, so the recording could be deleted. It is now kept and transcribed next time. Found in testing.
- **Lower memory peak while processing with Whisper** (TestFlight 202612280227). Whisper stayed in memory for 2 minutes after its last clip, so finding speakers ran on top of it. It is now unloaded before speakers are found (unless it is transcribing at that moment), and loads again for the next conversation, which took 2 to 3 seconds on an M5 Mac. Conversations transcribed by Apple's engine are unaffected.
- **"OpenMic closed unexpectedly" no longer counts background launches** (TestFlight 202612280227; Today card and App health). When iOS started OpenMic in the background, the run could be noted as on screen before iOS said so, and closing it to free memory, which is normal, then looked like a close on screen. A run now counts as on screen only once the app is active.
- **OpenMic no longer takes too long to start in the background** (TestFlight 202612262150; 3 closes on an iPhone 15 Pro, 2026-12-17: two on build 202612171307, and one on 202612162239 that is very likely the same; iOS code 0x8BADF00D). At launch it looks for recordings that were cut off, and to do that it opened every saved audio file before finishing. iOS allows 10 seconds.
  - It now only opens files that no conversation has, and does it without blocking the launch.
- **Far fewer writes to the iPhone's storage** (TestFlight 202612262150; 17 GB written in under a day on an iPhone Duo, build 202612171307). Each time a screen loaded the conversation list, the database sorted it in a temporary file on disk, about 1.3 MB per load with 600 conversations.
  - Conversations now have a date index, so loading a list writes next to nothing. The index is added to your existing database when you update.
- **No more crash when the mic restarts while the input changes** (TestFlight 202612240405; crash on build 202612171307, iPhone Duo, 2026-12-22 1:19 PM ET, in the background). Restarting listening read the mic's format, then started recording with it; if AirPods, a call or another route change swapped the mic in between, Apple's audio engine raised an error Swift can't catch and the app closed.
  - Recording now uses the mic's format at the moment it starts, and adapts if the format changes mid-stream.
  - If Apple's audio engine still raises, OpenMic catches it and retries the restart instead of closing.
- **No more force-close when you leave the app while it's catching up** (TestFlight 202612162239; crash on build 202612150308, iPhone Duo, 2026-12-15 5:37 PM ET; iOS code 0xdead10cc). When you open OpenMic it retries waiting summaries and checks older meetings. If you switched away while it was saving, iOS suspended the app mid-write and then killed it for holding the database lock.
  - That catch-up now asks iOS for extra time (a background task) and holds it until it finishes.
  - When you leave the app and it isn't listening, catch-up stops after the conversation it's on, saves, and hands the time back. If iOS takes the time back early, unsaved changes are saved first.
- **Tapped lines play their own words** (TestFlight 202612161556; Javier 2026-12-16, build 202612160500: "a lot of misaligned audio against the text"). Measured with test speech of known timing, recorded, transcribed and cut by the app's own code.
  - **Cause:** Whisper gets a list of names to spell (your corrections, People, calendar attendees). WhisperKit counted that list as part of the speech when it timed the words, so with 12 names every word was about 10 s off and most had no length. OpenMic now skips the list when timing words. The names still help spelling.
  - **Start in the right clip:** a line heard a moment too early used to start in the clip before, which put it on the far side of the silence between them (8 s in the test). It now starts where its own clip starts.
  - **One line per sentence:** with names, Whisper wrote up to half a minute as one line. Those lines are now cut at sentence ends, so a tap plays one sentence. A short reply with no pause before it stays with the sentence it follows.
  - **Older Whisper conversations are fixed automatically** (Javier chose this 2026-12-16): each one whose audio is still kept is re-transcribed once, while charging, like Settings › Re-transcribe. Speakers and your edits carry over by their words, not by the old (wrong) times. Conversations whose audio was already deleted keep their old times.
  - **Fix (TestFlight 202612171307):** in build 202612161556 the older conversations were only queued when new audio was processed, so with listening off nothing was queued (Javier 2026-12-17: an old meeting still showed no Undo or "Waiting in line"). They are now queued when the app opens (the conversation shows "Waiting in line · runs while charging"), and OpenMic asks iOS for time on the charger, so it also runs when you plug in with the app closed. A run cut off when iOS suspends the app carries on in that charger time. A meeting split later is fixed too.
- **Tapping a line plays that line, not a quarter second of something else** (TestFlight 202612160500; Javier 2026-12-16, build 202612160333: "Give me your hand…" played a blip of the wrong sound; an Unknown line still opened the menu).
  - A line that starts just after an audio chunk ended was matched to that chunk by the 0.3 s lead-in alone, so only the chunk's last 0.25 s played. Now only chunks that hold the line itself count; the lead-in is added afterwards.
  - The player now cuts the line's audio out of its chunk exactly before playing. Jumping inside the saved files was unreliable: past a file's real end it restarted at 0:00.
  - A line whose chunks hold under a quarter of it (at least 0.3 s) counts as having no audio, instead of playing a fragment of the wrong sound.
  - The 2 s allowance from the last fix is now 0.6 s after a chunk's end only, the most an older chunk's file runs past its saved end.
  - **More › Copy Audio Timing** copies a report of the conversation's audio chunks and lines (times, speakers, first words, no audio) to paste here when a line still won't play.
- **"Summaries are unavailable right now" now says why, and Summarize Now visibly works** (TestFlight 202612160443; Javier 2026-12-16: an orange banner with no reason, and Try Again seemed to do nothing). Long conversations (1h 09m, 35m) had no summary because one Apple Intelligence request took longer than the 3-minute limit, which showed as the catch-all message. Try Again then waited out a hidden 2-minute pause and re-ran every part with no sign of progress. What changed:
  - The banner says how many conversations are waiting and why: **"2 long conversations are waiting for a summary. Apple Intelligence ran out of time. OpenMic finishes them while charging."** iOS limiting Apple Intelligence in the background has its own wording.
  - **Summarize Now** starts right away (no pause) and shows **Summarizing 1 of 2…**, the conversation, **part 3 of 9** and a progress bar. The X hides it; the work carries on.
  - If it still fails: **"1 conversation still has no summary"** with the reason and **Try Again**. When they're done: a green **Summaries ready** note that hides itself after 4 seconds.
  - Each waiting conversation shows **Summary waiting** on its Today card (**Summarizing…** while it runs).
  - A part of a long conversation that runs out of time is read again as two halves instead of losing the whole summary; a final step that runs out of time retries once with less to read.
  - Waiting summaries also start when you plug in the iPhone with OpenMic open.
  - Apple Intelligence off, still downloading, or an unsupported language keep their own banner with the Settings fix.
- **The Lock Screen card never says "Listening" when OpenMic isn't recording** (TestFlight 202612160333; Javier 2026-12-15: card showed green "Listening 1:52:07" while Today said "Not listening"). The card had stopped getting updates at 4:30 PM and kept its old green look and timer. What changed:
  - The card is worked out from the recorder's own state, the same one Today shows. **Listening** only when the mic is recording; a call, another app or a restart shows orange **Paused**.
  - Every update first checks the cards really on screen: a card left from an earlier run is taken over and corrected, and extra cards are removed.
  - Updates are sent one after another, in order, so an older one can't land last.
  - **The card says it in words** (Javier 2026-12-16, option C): the title line reads **Listening · Recording** or **Paused · Not recording** (one line), the island title reads **Recording** or **Not recording**, and the round button is now a worded **Pause** or **Resume** button.
  - While listening, the app re-confirms the card every 2 minutes. If it stops (iOS closed OpenMic, an update was lost), after 5 minutes the card turns grey and says **Not confirmed · Open app** instead of a green "Listening".
- **Tapping a sentence plays it again instead of opening the menu** (TestFlight 202612160333; Javier 2026-12-15, with Delete audio after at 30 days). A tap opens the menu only when OpenMic finds no saved audio for that line, and some lines with kept audio looked like they had none:
  - **Meeting splits:** audio is saved in chunks of up to 60 s. When a meeting was split out, a chunk that straddled the cut went to only one side, so the other side's lines lost their audio. It now goes to both sides, and the file is deleted only when neither needs it. Meetings split earlier get the missing chunk back once, on the next processing run.
  - **Timing:** each chunk's start was saved about half a second late (the moment speech was confirmed, not the start of the 0.5 s kept before it), so lines at the end of a chunk could land just outside it. New chunks save the true start, and a line up to 2 s outside a chunk now plays from it.
- **No more Russian "Продолжение следует..." lines** (TestFlight 202612150308; Javier 2026-12-14: the same Russian words kept showing up as "Unknown" between English lines). It means "To be continued..." and is a known Whisper glitch: on silence or noise Whisper guessed the language, sometimes guessed Russian, and wrote a subtitle line from its training. What changed:
  - Whisper is now told the language (your iPhone's language) instead of guessing it.
  - Subtitle credit lines in other languages ("Продолжение следует", "Subtítulos realizados por…") are always dropped, and sound captions like "*pain*" are removed.
  - Names from People are now really used as Whisper hints (they were being skipped).
  - Existing transcripts are cleaned once on the next processing run. Lines you edited are not touched.
- **Listening no longer stops on its own after a call or AirPods** (TestFlight 202612142015; Javier 2026-12-14: "recording less and then also stopping"; it happened with AirPods and a call). When a restart failed, OpenMic tried 3 times in about 1.5 seconds and then gave up with "Paused. Tap to resume". iOS often refuses a restart for a moment while a call ends or AirPods switch, and always refuses one in the background if the audio session was closed, so listening stayed off until the app was opened. What changed:
  - The audio session stays open through every restart: AirPods or a car connecting or disconnecting, a mic switch, playing back a line, Ask by voice. Only **Pause** closes it.
  - After the quick retries, OpenMic keeps checking every 5 s (as it already did during calls) and only asks for a tap after 30 min. Opening the app restarts it at once.
  - The banner says why: "Another app is using the microphone" only when iOS says so. When iOS refused because OpenMic was in the background, it says "iOS stopped the microphone while OpenMic was in the background."
  - Playing a transcript line while listening no longer switches the audio session to playback-only and back.
- **Quiet or far-away speech is no longer deleted** (TestFlight 202612142015; Javier 2026-12-14: "recording less"). Since the typing-noise fix (Dec 12), any clip the sound check didn't clearly hear as speech had its audio deleted, which could include quiet talk or a phone in a pocket. Now only clips that are mostly keyboard typing with no speech are skipped. Made-up "Thank you" lines are still dropped line by line.
- **To-dos scrolling no longer stutters** (TestFlight 202612131516; Javier 2026-12-13, on 202612130653: "a slight stutter"). Each row builds its Reassign menu as it scrolls into view, and working out that menu's names read the transcript lines of every conversation to find their speakers, once per row. The names are now worked out once and kept until a conversation changes, and the groups, review card and tab counts are worked out once per change instead of several times per redraw.
- **The To-dos tab scrolls smoothly** (TestFlight 202612130653; Javier 2026-12-13: "lag and a non-smooth scroll"). Every redraw (a checkmark, the Undo toast, a background save while conversations are processed) re-read and decoded the to-dos of every conversation about 7 times. Now they are read once and kept until a to-do changes. The "My open to-dos" tile on Today works the same way.
- **Ask no longer freezes the screen while it searches** (TestFlight 202612130620; performance audit, Javier 2026-12-13: "no lag, glitches or slowdowns"). Searching a 300-conversation library took 250–350 ms on the main thread on the iPhone 15 Pro simulator, longer on a phone. The search now runs on its own database connection in the background, so typing, scrolling and the keyboard stay smooth.
- **Taps on a long conversation respond right away** (TestFlight 202612130620). Every tap, highlight or playback step rebuilt the whole transcript layout: 11–21 ms per tap for a 1-hour conversation on the simulator, enough to drop frames on a 120 Hz screen. It is now rebuilt only when lines are added, removed or change speaker (under 2 ms per tap).
- **Long conversations get a summary again** (TestFlight 202612130615; Javier 2026-12-13: a 1h 41m conversation from Dec 11 showed only its first words as the title). Two things could stop the whole summary: one part of the conversation that Apple's safety filter declined or couldn't read (noise, a mix of languages), or notes from a long conversation that were too long for the final step. Now a declined part is skipped and the rest is summarized, and long notes are condensed until they fit. Every conversation still without a summary is tried once more after the update.
- **Older conversations are checked for meetings by themselves** (TestFlight 202612130615; Javier 2026-12-13: no conversation showed "Meeting: " after the update). Meetings in conversations recorded before meeting detection were only found after tapping Settings › Meetings › Check older conversations, so nothing got the new title. OpenMic now runs that check on its own when the app opens or works in the background: a few conversations at a time on battery, all of them while charging, until every one is checked. It follows Settings › Processing (Battery saver waits for the charger), skips Find unscheduled meetings when it's off, and sends one "Processing finished" notice when the last one is done. The button still works if you want it all now. Conversations whose transcript is gone are marked checked, so the section can read "All checked".
- **Changing a speaker no longer closes the app** (TestFlight 202612130540; Javier 2026-12-13, iPhone Duo, build 202612130429: "crashes" in the Library and in conversations, straight to the Home Screen with no feedback prompt). It wasn't a code crash: iOS closed OpenMic for using too much memory, so no crash report was made. After a speaker change, OpenMic checks the rest of the conversation by voice. On a 1-hour conversation that meant dozens of voice checks in a row, and on the GPU each one built and kept a new compute graph, until the app hit iOS's limit about 6 seconds later. What changed:
  - The voice model runs on the Neural Engine and CPU only, so nothing piles up on the GPU.
  - One speaker change checks at most the 12 longest runs of Unknown lines (1–2 s runs rarely give a voice anyway).
  - Voice checks run one at a time, and audio is read off the main thread.
  - A paragraph changes speaker in one step: one save and one Ask index refresh, done in the background, instead of one per line.
  - Lines replaced while voices are checked (Re-transcribe, Undo) are skipped instead of edited.
- **Long transcripts scroll smoothly again** (Javier 2026-12-13: a 1h 07m conversation scrolled very slowly). Since tap/hold on sentences, every paragraph on screen redrew itself on every scroll frame to track its position. Now the touch position is read only when you tap or hold.
- **Two people in one paragraph can be split apart** (TestFlight 202612130429; Javier 2026-12-13: an "Unknown" paragraph held two speakers and there was no way to pick a speaker for one sentence).
  - **Said by… is always in the hold menu.** Touch and hold a sentence, then **Said by…**: this conversation's other speakers, **You**, your People and **Someone New…**. It used to appear only when OpenMic had already found a second voice, so it was missing on Unknown paragraphs. The paragraph splits at that sentence, OpenMic learns that voice from it (as with any tag), and a toast offers **Undo**.
  - **Lines are cut where the voice changes.** Apple's and Whisper's recognizers return long lines, and each line got one speaker by majority, so a short reply was swallowed by the other person. OpenMic now keeps when each word was said and, when finding speakers, cuts a line where the voice changes (each side needs 2+ words and about 1 second of speech). Lines you edited stay whole. Applies to new conversations, Re-transcribe and Find Speakers Again on conversations transcribed from this build on.
- **Re-transcribe no longer looks stuck at "100%"** (TestFlight 202612130350; Javier 2026-12-13: "100%" with "29 waiting" while charging, and nothing moved; "Redoing 1 of 13" under it didn't move either). What was wrong, and what changed:
  - The bar only counted listening to the audio again. Cleanup, the summary and its check came after it and could take many minutes on a long conversation, with the bar already full. Settings now shows **Conversation 1 of 30**, the step (**Listening again**, **Finding speakers**, **Cleaning up the transcript · part 12 of 32**, **Rewriting the summary**), and a percentage that only reaches 100% when that conversation is done. Below it: **29 more after this one**. "Redo older conversations" shows its step the same way.
  - One Apple Intelligence request that never answered could hold up every summary, cleanup, Re-transcribe and Redo until the app was restarted. Each request now has a time limit (3 minutes; Ask 90 seconds). A request that runs out is dropped, background AI work pauses 2 minutes so the model can catch up, and then the work goes on; a summary that couldn't be redone keeps its old one and its title.
  - Redo and Re-transcribe both started with the newest conversation, so they could work on the same one at once and each ran at half speed. Redo now leaves conversations waiting for Re-transcribe to it, since Re-transcribe does the same cleanup and check.
  - New conversations no longer wait for the whole Re-transcribe queue. Re-transcribe now steps aside between conversations.
  - If the app closes after the new transcript is saved but before the summary is redone, it finishes next time instead of leaving the old summary on the new transcript. Opening the app on the charger picks the queue up again.
- **Speakers are found again: every line said "Unknown"** (TestFlight 202612121423; Javier 2026-12-12). The audio folder is in "Application Support", which has a space in its name, and the check for whether a clip exists used an encoded path ("Application%20Support"). Every clip looked missing, so voices were never separated and conversations said the audio was deleted, even though Play and transcripts worked. This also broke "Me", voice learning, relabel by voice and Re-transcribe. Open a conversation whose audio is still kept and tap **Find Speakers Again**. Clips are also now read to the end in chunks, as a safety change.
- **Speaker labels no longer stop at a quiet stretch** (Javier 2026-12-12: "like zero" recognitions). When one 10-minute stretch of a conversation had no clear speech, separating voices stopped there, so the rest of the conversation (or all of it) got no speakers and no "Me". That stretch is now skipped and the rest is labeled. Each conversation also logs, on the iPhone only, how close the nearest voice came to yours, so missed matches can be measured.
- **"The audio was already deleted" no longer shows while the audio is kept** (Javier 2026-12-12, with Delete audio after set to 30 days). That note now appears only when the audio files are really gone. If the audio is kept but couldn't be read, the People row says to try again and offers **Find Speakers Again**, including on conversations that already show the wrong note.

### Changed (next build)
- **Tap a sentence to play it; touch and hold for Edit Line and Copy** (TestFlight 202612121451; Javier 2026-12-12). The pop-up that repeated the sentence in quotes is gone. In Paragraphs view a tap highlights the sentence and plays from there. Touch and hold highlights it and opens the iOS edit menu right at your thumb: **Edit Line**, **Copy**, **Revert to What Was Heard** (edited lines) and **Said by…**. When audio isn't kept, a tap opens the same menu because there is nothing to play.
- **Tap-to-play stays hidden until you keep audio** (Harvey 2026-12-08). With Delete audio after set to Right away (the default), there is no Play option, swipe or "tap to play" hint, even while audio is held 24 hours for voice learning. Choosing 7 days or longer turns it on for lines whose audio is still kept.

### Added (next build)
- **Today tells you when OpenMic ran out of memory, froze or crashed** (TestFlight 202612130653; performance audit; Javier chose option A, 2026-12-13). Apple's MetricKit reports stay on the iPhone, so problems couldn't reach the twice-daily crash check. Now a card on Today shows once per new problem: "OpenMic was closed for using too much memory" (or froze, or crashed), with **Share Report** (counts, times and code locations, never audio or transcript text) and **Dismiss**. Settings › Battery › App health lists what's new at the top; viewing it also clears the card. Being closed to free memory in the background is normal for every app and isn't shown. iOS only counts memory closes in a daily report, up to a day later, so OpenMic also notes when it is on screen: if it opens again after disappearing while on screen (no normal close, update, iOS update, restart or Xcode stop), the card shows right away as "OpenMic closed unexpectedly" (Javier 2026-12-13: "Yes include"). This is the same check crash tools such as Sentry and Firebase use.
- **Meeting titles start with "Meeting: "** (Javier 2026-12-12). Meetings OpenMic is sure about are named "Meeting: …": calendar meetings, meetings found with high confidence (clear start and closing words), and ones you mark as a meeting or split out (Javier 2026-12-12, voice). A "probably a meeting" or a "Meeting inside" band gets it only once you split it out or mark it, so meetings stand out in Today and the Library and are easy to search. Past meetings are renamed the next time the app opens. Changing a meeting to Everyday (or Not a Meeting) removes the prefix. Emailed minutes keep the subject "Minutes: <title>" without doubling it.
- **"Processing finished" notifications for testing** (Harvey 2026-12-12: "44 out of 44 conversations have completed processing"). Settings › **Testing** › **Notify when processing finishes** (on). One notification when a run ends: new conversations ("Processing finished · 44 of 44 conversations have completed processing."), Re-transcribe, Redo older conversations, Update older summaries and the meeting check. It says how many couldn't be processed, or "paused" with how many are done when a run stops early (the rest continue on the next charge).
  - **Notify for:** Runs of 3 or more (default), Every run (includes "1 of 1" after each conversation), or Only runs I start. Runs you start from Settings or a conversation always notify.
  - **Tap** opens **What's this?**: what that processing does in plain words, this run's result, and where its setting lives. **Press and hold** gives **What's this?** and **Open Setting**, which goes straight to that part of Settings.
- **Finds meetings that aren't on your calendar** (TestFlight 202612120216; Harvey 2026-12-12, voice call: "yes" to build with these answers). After a conversation is transcribed, OpenMic looks for where a meeting starts and ends, on this iPhone:
  - **Start:** start words ("Can everyone hear me?", "Okay, let's get started", "Are we ready?"; "Hi, how's everyone doing?" and "Let's wait a few minutes for others to join" count less; "How was everybody's weekend?" only as a hint) plus 2 or more people trading turns for 2 minutes. "Sorry I'm late" means it was already underway, so the start moves back as far as 10 minutes.
  - **End:** closing words ("Let's wrap up", "Thanks, everyone", "I'll send out the notes"; "Talk soon" and "Have a good one" count less), then 45 seconds of quiet. With no closing words, 3 minutes of quiet. "I have to drop" alone isn't the end. Closing words near a typical length (30 or 60 min) count 1.5x.
  - The phrase list is a set of hints, not exact matches: words can sit in between, and Apple's on-device model marks lines that mean the same thing in other words.
  - **Clear meeting:** it becomes its own conversation, labeled Meeting · detected; the chat before and after get their own rows. **Less sure** (clear start, unclear end): it stays in its conversation as a "Meeting inside" row with a one-tap **Split**.
  - **Back-to-back meetings** split when a new round of greetings follows closing words, or new voices greet near a typical length.
  - A pause inside a meeting (a break, screen sharing) no longer cuts it in two: a meeting with no closing words continues into the next conversation if the quiet was under 3 minutes.
  - Tap the meeting row to see why (the cues heard, with times), **Split Into Its Own Conversation**, or **Not a Meeting**.
- **Settings › Meetings:** Find unscheduled meetings (on), Split chat before and after (on), How sure (Fewer / Balanced / More), quiet after closing words (45 s), quiet with no closing words (3 min), typical meeting lengths (30 and 60 min). **Check older conversations** runs the same detection on every conversation that still has a transcript and rewrites its Outcomes; pins, edits and checked-off to-dos are kept.
- **Outcomes card** (Harvey 2026-12-12: "current to-dos are weak"). Its own section right under the summary: **Decisions**, **Action items** (owner and due date when said, otherwise **Unassigned**) and **Follow-ups**. Always on meetings; on everyday chats only when there's a clear commitment (a named owner or a date). Meeting minutes now also list follow-ups.
- **Sure vs. unsure action items:** a to-do whose source lines show a commitment ("I'll take care of that", "Can you look into…", "Let's follow up on…", "Someone needs to…", "by Friday") or a date goes straight to To-dos (delete has Undo). Others are marked **Check** and wait in To-dos › Review (new **Keep** button), and aren't sent to Reminders until kept or assigned.
- **Choose the transcription engine: Apple or Whisper** (TestFlight 202612092221; Harvey 2026-12-09: "a configuration in settings that chooses what we have now or this other option"; one choice for new conversations and Re-transcribe). Settings › **Transcription engine**:
  - **Apple (built-in)**, the default: fast, no download.
  - **Whisper large-v3 turbo** (OpenAI's open model, run by WhisperKit on the Neural Engine): usually better with accents, noise and names, but slower and uses more battery. Picking it downloads the model once (about 632 MB, Wi-Fi only, not backed up). Until it's downloaded, or if it ever fails, Apple keeps transcribing. **Delete Whisper Model** frees the space.
  - Audio never leaves the iPhone; only the model is downloaded.
- **Re-transcribe** (backlog "Re-transcribe old audio with a better model", made a priority 2026-12-09):
  - One conversation: ••• › **Re-transcribe with Whisper** (or Apple). All kept audio: Settings › Re-transcribe › **Start**.
  - Runs while the iPhone is charging ("Waiting for the charger" until then, with Cancel). The old transcript stays until the new one is done.
  - Keeps your edited lines, speaker names and pins. Speakers carry over by time; cleanup, summary, to-dos and Ask search are redone.
  - A small tag shows which engine wrote the transcript, with **Undo** to put the previous one back.
  - Needs the audio: set Privacy › Delete audio after to 7 days or longer (the default, Right away, keeps none).
- **App health reports (MetricKit)** (Harvey 2026-12-09: diagnose before fixing). Settings › Battery › **App health** shows what Apple's MetricKit reports about OpenMic on this iPhone:
  - When and why iOS stopped the app, foreground and background (memory limit, memory pressure, CPU limit, watchdog, locked file, background task timeout), which TestFlight crash reports miss.
  - Per day: background listening time, CPU time and peak memory.
  - Crashes, hangs, CPU and disk-write exceptions and slow launches.
  - **Share reports** exports a CSV summary plus the raw MetricKit JSON, so a tester (Lana's iPhone 15 Pro first) can send them. Reports hold counts, timings and call stacks only, never audio or transcripts, and stay on the iPhone unless shared. The first daily report arrives about a day after installing.
- **Naming someone relabels the rest of the conversation by voice** (Harvey chose "Build as shown" 2026-12-09). After you name a speaker or tag a line, other lines whose voice strongly matches that person (cosine 0.72 or higher, and closer to them than to anyone else named) take the name too. They flash yellow for about 2 seconds and a toast says "Also labeled N lines as <name> by voice" with **Undo**. Never by position: weaker or ambiguous matches stay as they were. Needs the conversation's audio to still be held.
- **Voice match** (Settings › Learning Voices; Harvey chose the picker 2026-12-09): how close a voice must be for those lines to follow. Stricter (0.80), Balanced (0.72, default) or More matches (0.66).
- **New Liquid Glass app icon** (Harvey chose option D 2026-12-09). A glass transcript card with the coral waveform in front: record, then text, then recall. It's a layered Icon Composer file (`App/Resources/AppIcon.icon`), so iOS adds the real glass, light and shadow and draws Default, Dark, Tinted and Clear versions from the one file. The wave bars are dark in Tinted and Clear so they stay readable at small sizes. It replaces the flat waveform icon.
- **Ask matches by meaning, not just keywords** (Harvey chose the bundled model 2026-12-08). A small search model (MiniLM, about 23 MB) now ships inside the app and runs on the iPhone, offline. Questions find passages that say the same thing in other words ("what did we decide about the launch?" finds "we agreed to ship the beta on Friday"). Apple's built-in sentence model fails to load on iOS 27, so Ask had been matching keywords only. Saved conversations are re-indexed once, in the background.
- **Tap a line to hear it** (Harvey approved A + B + C 2026-12-08).
  - Tap a sentence and choose **Play** (or swipe right on a line in Lines view). Playback starts a moment before the line so the first word isn't clipped.
  - A floating player follows along: the line being played is highlighted and scrolled into view, with pause, who is speaking and when, progress, speed (1×, 1.5×, 2×) and close.
  - It stops at the end of the paragraph unless **Keep Playing** is on (in the speed menu).
  - Listening pauses while audio plays, so OpenMic doesn't record itself, and resumes when you stop.
  - Play only shows when that line's audio is still kept.
- **Delete audio after** (Settings › Privacy) replaces the "Keep audio recordings" switch, with the same kind of choices as transcripts: Right away, 7 days, 30 days, 1 year, Never.
  - Audio is never kept longer than its transcript.
  - "Use voice to learn who's speaking" still keeps audio for at least 24 hours.
  - If Keep audio was on, it becomes Never; if it was off, Right away.
  - Fixed: choosing Never for transcripts was read as 30 days by the cleanup.

### Build and release (2026-12-08)
- **One main branch.** The Watch app, the TestFlight fixes and the foundation work are all on `main` now. TestFlight builds come only from `main`.
- **Xcode Cloud ready.** `ci_scripts/ci_post_clone.sh` generates the project (with the Watch app) and stamps the build number, so Xcode Cloud can test and upload each push to `main`. See docs/RELEASING.md.
- **GitHub app tests skip instead of failing** until GitHub's runners have Xcode 27. They post a notice. Core tests and SwiftLint still run.

### Added (docs)
- Backlog reviewed against what's built (2026-12-08): built items marked or removed, the Ask keyboard item dropped, the Watch section and timeline brought up to date.
- **How OpenMic works** reference (`docs/HOW-IT-WORKS.md`), decision log (`docs/DECISIONS.md`), a build-and-roadmap timeline and an architecture diagram, both generated from JSON with `make diagrams`.
- Docs stay current: `CLAUDE.md` rules, a PR template checklist, and a CI job that fails when app code changes without docs (skip with the `no-docs` label).

### Fixed (next build)
- **Keyboard typing turned into "Thank you, thank you, thank you"** (reported 2026-12-12). The mic only checked loudness, so fast typing near the iPhone saved a clip, and the speech recognizer (Whisper most of all) made up stock phrases from the clicks. Now:
  - Each clip is checked by Apple's built-in sound classifier (on device) before it's transcribed. A clip with no speech in it (typing, clicks, other noise) is skipped and its audio deleted.
  - Lines that look like made-up noise ("Thank you.", "you", "Thanks for watching!") are kept only where speech was actually heard. Real "thank you"s while people talk stay.
  - Whisper also drops segments it rates as no speech (OpenAI's no-speech + low-confidence rule).
  - Older transcripts are cleaned once: loops of "Thank you" (three or more in a row) and caption outros are removed. A single "Thank you" stays, and lines you edited are never touched.
- **Crash after tapping a notification** (TestFlight build 202612092221, Dec 11). Tapping a notification such as Resume Listening could close the app. iOS requires the app to answer a notification tap on the main thread, and OpenMic answered from a background thread. It now always answers on the main thread.
- **"I confirm … agreed to be recognized" is asked once per person** (Harvey 2026-12-09). Your OK was only saved together with a learned voice, so when the voice couldn't be read yet it was dropped and the checkbox came back. Now it's saved the first time on that person's profile (the same one behind People), with the date. After that, Who Is This? no longer shows Remember voice for them, and their voice is learned quietly once there's enough of their speech. Voices saved earlier are linked to their profile at launch. Forget withdraws the OK; removing someone from People also deletes their voice.
- **"Audio is already deleted" showed when the audio was still there** (Harvey 2026-12-09). Remembering or tagging a voice said the audio was deleted whenever it couldn't read a voice, even when the person just had too little clear speech (under about 3 seconds). Now it says "Not enough of Jennifer's voice here yet…", and naming more of that person's lines tries again without asking for consent twice. "Deleted" only shows when the audio is really gone.
- **Conversations stuck on "Waiting"** (Harvey 2026-12-08: a 1-hour meeting and several short ones waited overnight). A conversation is closed in memory. If the app was quit while one was still open, and all of its audio was already transcribed, it kept saying Waiting forever and was never labeled or summarized. Now any waiting conversation that isn't the one being recorded, and has no audio left to transcribe, moves on to speaker labels and a summary on the next run. Very short ones are removed as usual.
- **Ask answered "You couldn't find…" with unrelated sources** (Harvey 2026-12-08, "What were the outcomes from Juan and Peter's meeting?").
  - Ask now finds conversations with everyone you name ("with Juan and Peter"), not just the first name it spots.
  - Questions about outcomes, decisions, next steps or a recap lead with that conversation's summary, key points and to-dos. If the conversation hasn't been summarized yet, the search line says "not summarized yet".
  - When the answer doesn't use any passage, they're listed as **Closest matches**, not Sources. A blank answer is never shown.
  - The answer says "I couldn't find…", never "You couldn't find…".
  - Naming a speaker updates Ask's search passages, so questions by name work right away.
- **Unknown lines are now decided by voice, and tagging teaches OpenMic who's who** (Harvey 2026-12-08).
  - Short lines the voice splitter didn't cover used to stay Unknown. Now each run of Unknown lines is sampled on its own and compared with the conversation's voices. Only a strong match (the same bar as recognizing you) labels it. Otherwise it stays Unknown, and OpenMic never guesses from the neighbouring line.
  - Saying who spoke a paragraph or line ("Who said this?", Unknown ▾, Said by…) now teaches that voice for next time. Your own voice always learns. For someone else, Who Is This? opens once with Remember voice ticked, because their voice needs their consent. After that, each tag quietly sharpens their voice.
  - If the audio is already gone, or "Recognize people I name" is off, a one-time note says so instead of failing silently.
- **Couldn't name speakers when voices weren't separated** (Harvey chose "Build both as shown" 2026-12-08). If splitting voices failed (for example, the voice models hadn't downloaded yet) or found nobody, no line got a speaker. The People row and the name menus then disappeared, with no sign why. Now:
  - The People row always shows, says why (models not downloaded, something went wrong, audio already deleted, or no separate voices), and offers **Find Speakers Again** when the audio is still there. After a failed split, the audio is held for 24 hours so you can retry.
  - Every paragraph and line has a name to tap. Unlabeled ones show a grey **Unknown ▾**. The menu lists the speakers in the conversation, You and your People, plus **Someone New…**, which opens Who Is This?.
- **Opening a long conversation, and going back to Library, took seconds.** The transcript re-sorted every line and searched for listening pauses again for each line and each paragraph, so the work grew with the square of the length (a 27-minute conversation meant hundreds of thousands of steps). It's now worked out once per update. Speaker lists no longer re-sort the transcript either. While a long conversation is transcribed, OpenMic saves every 15 seconds instead of after every clip, so open screens aren't reloaded hundreds of times.
- **Crash a few seconds after opening the app** (TestFlight build 202612070530, iOS 27.3 beta, 3 crashes in a row on 2026-12-07). The crash was inside Apple's on-device AI (Foundation Models) while launch-time summary retries could overlap other AI work. Now only one AI request runs at a time across the app, summaries wait until 30 seconds after launch, and each request checks that Apple Intelligence is still ready before it starts. Ask answers don't wait for the launch delay.
- **Conversations that disappeared after a restart come back.** On launch, OpenMic looks for a database an earlier build set aside (default.corrupt-<time>.store) and copies its conversations back: transcripts, summaries, to-dos, search passages and places, plus audio still waiting to be transcribed. It skips anything already there and removes the duplicates made from leftover audio. Each set-aside file is used once and never deleted.
- **Setup shown again after restarting the iPhone.** Places can wake OpenMic before the first unlock after a restart, when iOS still keeps the app's files locked. OpenMic read "setup not done" and showed the intro again, and took the locked database for a broken one and set it aside. Now the app waits for the first unlock before opening its data, and a locked database is never set aside. When a database really is broken, its journal files (-wal, -shm) are moved with it, so the backup is complete.
- **Sluggish scrolling and missed taps while processing.** Reading up to 10 minutes of audio for speaker labels, and building the search index, ran on the main (screen) thread. Both now run in the background. The one-time upgrade of older summaries ran on every return to the app; now it runs once per launch, with its search work in the background. Reminders changes are checked at most every 5 minutes instead of on every return to the app.
- **Setup steps show what iOS already allows.** iOS only shows a permission prompt once per app; if you allowed it before, there's nothing to show. The Places step now works like the other steps: "Allowed" (with While Using or Always), "Turned off" with Open Settings, or Turn On Places. Notifications show "Allowed" if already allowed. Every step updates when you come back from the Settings app. Settings › Location now says "Off in iOS Settings" or "Not asked yet" instead of always "While Using".
- **Old to-dos stuck after fixing the transcript.** "Update Summary" kept a to-do the new summary no longer mentions whenever it had a due date, because the summarizer's own due date was treated as something you set. Now only to-dos you touched stay: checked off, edited, snoozed or deleted. A due date you pick in Edit To-do counts as an edit. A stale to-do already synced to Reminders is removed from Reminders too.
- **Smarter to-do tags.** "Work" now only comes from a work context: a meeting, a place named Work or an office, or a calendar event. Everyday conversations get Personal, Errand or Follow-up. Tags you set yourself are kept.

### Changed (next build)
- **More accurate transcripts and summaries** (Harvey chose "All three" 2026-12-08).
  - **One continuous transcript.** A conversation's clips are joined (up to 10 minutes at a time) and transcribed in one pass, so sentences that cross a clip edge stay whole and the recognizer keeps earlier context. Names from People, calendar attendees and your past corrections are recognition hints. If that isn't possible, it falls back to clip by clip.
  - **Transcript cleanup** (Settings › Transcripts: As heard / Light / Smart, default Smart). After speaker labels, the on-device model reads ~250 words at a time with the lines before them and fixes punctuation, fillers and repeats (Light), and clearly misheard words (Smart). Guardrails reject anything that strays from what was heard (Light: only removals; Smart: a few word changes, no new numbers). What was heard is kept: tap a sentence to see it and Restore What Was Heard. Lines you edited or restored are left alone. Paragraphs show "Cleaned up".
  - **Summaries checked against the transcript** (Settings › Transcripts, on by default). Slices are sized for the on-device model (~1,500 words instead of 3,500, which overflowed it), split on whole lines, and carry a "story so far". Each summary sentence, note and to-do is then checked against the lines it cites: wrong details (like who will do something) are fixed and unsupported sentences dropped, never more than half. The summary shows "Checked against transcript · N fixed".
  - **Redo older conversations** (Settings › Transcripts) cleans up and re-checks earlier conversations; edits, pins and to-dos are kept.
- **Cloud summaries hidden for now** (Harvey chose 2026-12-08). The Private Cloud Compute switch never worked: Apple has to approve an app first (a managed entitlement), and OpenMic isn't approved, so it silently stayed on device. Settings › Intelligence now just says "On device", and setup no longer asks. The code stays behind a flag (`ModelFactory.cloudChoiceEnabled`) for when Apple approves.
- **Processing queue, oldest first** (Harvey approved 2026-12-07). OpenMic finishes one conversation at a time, oldest first: it transcribes all of a conversation's clips, then labels speakers and summarizes, before moving on. Yesterday's conversations no longer wait behind today's.
  - The Today card shows "Processing 2 of 4" with a progress bar and "Now: Yesterday 2:35 PM · transcribing". When idle it shows "N conversations waiting".
  - Rows in Today and Library show **Now**, **Next** or **Waiting · 4th**.
  - **Try Again** on conversations that couldn't be transcribed. Their clips are now kept for a retry instead of being dropped, and they also retry by themselves while charging, at most once an hour. Older failed conversations retry from any audio still on the iPhone.
- **Review To-dos** (Harvey approved 2026-12-06). The yellow card now reads "N to-dos to review". It covers to-dos with no owner and ones that sound like an idea rather than a task, which get a "Sounds like an idea, not a task" warning.
  - Each item gets three one-tap choices: **It's mine**, **Assign…** (People or Add Person) and **Not a to-do**. Swipe left also works.
  - **Not a to-do** removes the item (with Undo) and remembers it. Future summaries skip to-dos with 60% or more word overlap. It's also in the To-dos list's swipe and long-press menus. "Delete everything" clears this memory.
- **Stricter to-do rules.** Summaries only create to-dos for real commitments ("I'll…", "I need to…", "let's…"), accepted requests and concrete errands. Wishes, ideas, "maybe someday", descriptions of what's happening right now, and TV, music or video lines are left out.
- **Transcript in paragraphs** (Harvey approved 2026-12-06). Back-to-back lines ("segments") from the same speaker now read as one paragraph, with the speaker's name and start time shown once. A new paragraph starts when the speaker changes, after a pause of more than 10 seconds, every minute in long monologues, and after a listening gap.
  - Tap a sentence to edit it, revert it, say who said it, or copy it. Each sentence is still its own segment, so source links, edits and Update Summary work as before.
  - Tapping a summary line scrolls to the paragraph and highlights only the source sentences.
  - Tap a paragraph's speaker name to change who said the whole paragraph, or to rename the speaker.
  - A Paragraphs | Lines switch above the transcript brings back the old one-line-per-segment view, and it's remembered.
- **My To-dos has three tabs: Mine · Others · Done** (Harvey picked layout A). Each to-do is in exactly one tab, so the counts no longer overlap.
  - Upcoming is gone. Each tab is grouped by date (Overdue, Today, Tomorrow, Next 7 Days, Later, No Date). A snoozed to-do stays in its tab under its snooze date instead of disappearing.
  - Others shows to-dos owned by people you've named. Tab counts follow the tag filter.
  - To-dos nobody owns yet ("Speaker 2", "Unknown") show as **Unassigned**. A yellow "N to-dos need an owner" card opens a list where you assign each one.
- **Cleaner owner picker** (Edit To-do, Reassign): Me, your People (with "Lana · Wife"), Unassigned, and Add Person…. Raw labels like "You", "Speaker" and "Unknown" no longer show; "You" counts as Me.
- **Easier-to-skim summaries:** one idea per line, a blank line between topics, and a bold label such as "Decisions" with bullets when 2+ points belong together. Every line still taps through to where it was said, and edits and pins are kept. Share uses the same layout. Older conversations show one sentence per line; "Update summary" gives them the new layout.

### Added (next build)
- **Apple Watch backup mic** (Option B, Harvey approved 2026-12-08). When your iPhone stops listening (a call, another app took the mic, iOS closed OpenMic, or it's out of range), your Watch offers **Record on Watch**.
  - The Watch records in 1-minute clips and sends them to the iPhone, now or when it's back in range. The Watch keeps a clip until the iPhone has it.
  - Your iPhone transcribes and labels speakers as usual. Watch lines show a small "Watch" label, and the pause reads "iPhone paused … · Apple Watch recorded", so the conversation has no hole.
  - One source per moment: Watch audio is used only when the iPhone wasn't listening, or was listening but heard no speech then. Nothing is transcribed twice.
  - When the iPhone is listening again, the Watch stops by itself. After a call or Siri, tap Continue (watchOS won't restart the mic on its own).
  - Silent clips are skipped. Up to 2 hours of unsent audio is kept on the Watch.
  - Also: "Record on Watch" in the Watch's press-and-hold mic menu, and on the iPhone's "Listening paused/stopped" alerts when they show on the Watch.
- **Email meeting minutes, phase 1** (Harvey approved 2026-12-07). Works with any address: Microsoft 365, Gmail or other.
  - **✉︎ on any meeting:** opens a ready-to-send email in Mail with the minutes in standard order: when and where, attendees, purpose, discussion, decisions, action items with owner and due date, open questions, next meeting. If Mail isn't set up, it falls back to your default mail app with plain text.
  - **"Minutes ready" notification** (Send = Ask, the default): once a meeting is summarized, a notification offers Send, Review First or Not Now. Send opens the email; Review First shows exactly what will be sent. iOS doesn't let apps send mail on their own, so you always tap Send. It only comes after you add a work email, and with "Only meetings on my calendar" on (the default), only for meetings matched to your calendar.
  - **Settings › Meeting Minutes:** work email, Ask or Never, only calendar meetings, and what to include: action items and decisions, discussion, your name instead of "you" (on by default, using Settings › Your Voice › first name), and the full transcript (off).
  - After you send, the meeting shows "Minutes emailed · time". Auto-send (phase 2, option C) still needs a sender service or Microsoft/Google sign-in plus a privacy review; it's shown as "Coming later".
- **People** (Add Person, or Settings › Other People › People): a name, a relationship (Spouse, Partner, Family, Friend, Coworker, Other) and an optional label such as "Wife". People appear in the owner picker and as quick picks in "Who Is This?". A coworker owning a to-do counts as work context for the Work tag.
  - "Offer to recognize their voice" only turns on Remember voice the next time you name them. Their voice is still saved only after the consent checkbox. People hold no voice data and are removed by "Delete everything".
- **Summaries by conversation type.** Meetings get standard minutes: when, where, attendees, purpose, discussion, decisions, action items, open questions and the next meeting. Everyday conversations get "the Gist": what it was about, what's worth remembering (people, places, recommendations, dates), promises and things to follow up on.
  - OpenMic picks the type from your calendar (opt-in, Settings › Summaries › "Use Calendar to spot meetings"), the length (around 15, 30 or 60 min), how many people spoke, meeting phrases and the place.
  - Tap the type badge on a conversation to change it; the summary is rewritten in that format and your pins and edits are kept.
  - Edit summary now groups lines by section (Decisions, Worth remembering, …).

### Added (Apple Watch, build 202612060335)
- **Apple Watch companion** (Option A, Harvey approved 2026-12-06): listening status and timer, Pause, press and hold to switch mic, To-dos › Mine with complete and Undo, quick Ask by voice, and complications. The iPhone does all the processing.
- **Flag this moment:** Double Tap on the Watch (or a top-right or center button, chosen in iPhone Settings › Apple Watch) saves the 45 s before and 15 s after. The iPhone highlights those lines, adds a flagged key point, suggests a to-do and lets Ask filter "flagged". Watches without Double Tap fall back to the top-right button.

### Added (build 11)
- **Your voice ("Me"):** Settings › Your Voice records a 30-second reading. New conversations then label you as "Me" automatically, so your to-dos are attributed to you.
  - Tapping a speaker and choosing "This is me" teaches OpenMic more, while that conversation's audio still exists ("Keep audio recordings" on).
  - Very close automatic matches also refine your voice over time (colds, rooms, AirPods).
  - The profile is stored only on this iPhone, excluded from backups, and removed by "Delete My Voice" or "Delete everything".
- **Recognize people you name (off by default):** Settings › Other People › "Recognize people I name".
  - When you name a speaker, "Remember [name]'s voice" appears. It saves only after you check "I confirm [name] agreed to be recognized".
  - Future conversations label remembered people automatically. When OpenMic is fairly but not fully sure, the speaker shows as "Maya?"; tap to confirm. Suggestions aren't used in summaries until confirmed.
  - Settings › Remembered Voices lists each person with the date they agreed, and lets you forget them one by one.
- **Use voice to learn who's speaking** (Settings › Learning Voices, off by default): holds each conversation's audio on the iPhone for 24 hours so "This is me" and "Remember voice" can learn from it, then deletes it. Without it (and without Keep audio recordings), audio is still deleted right after transcription.
- Naming a speaker now opens a "Who Is This?" sheet instead of an alert.

### Changed (build 14)
- When summaries can't run, the Today banner now says why and what to do: Apple Intelligence is off (with the Settings path), still downloading, the iPhone's language isn't supported, the iPhone can't run it, or Apple's safety filter declined that conversation. It no longer says "will try again automatically" when it can't.
- Conversations saved without a summary (Apple Intelligence off, downloading or busy) are summarized automatically once it's available, and the banner clears.

### Fixed (build 13)
- Crash on the Today screen (9 TestFlight crash reports, builds 8–12): a card could redraw a conversation that OpenMic had just deleted for being too short. Every screen that lists conversations now skips deleted ones, and an open conversation shows "Conversation Removed".
- Each TestFlight upload keeps its crash symbols (build/dSYMs/<build>) so older crash reports stay readable.

### Added (build 12)
- **Ask suggestions from your own conversations:** suggested questions are built on this iPhone from the last 7 days (named people, open to-dos, places, topics). Generic questions remain as a fallback.
  - Three layouts, picked in Settings › Ask › Suggestions with a preview of each: **Smarter list** (default, with a "why" line and Shuffle), **Grouped rows** and **By recent conversation**.

### Changed (build 12)
- **Send after pause** (Settings › Ask): choose how long a pause sends a spoken question: Fast (1 s, the new default), Normal (1.5 s, the old timing) or Relaxed (2.5 s). Nothing said for 8 s still cancels.

### Changed (build 11)
- Gap markers say why listening paused: "(Phone call)" for Phone, FaceTime and VoIP calls, "(AirPods disconnected)", "(Mic muted)" or "(Another app)".

### Fixed (build 10)
- Crash when another app (for example a voice assistant or dictation) took the mic while listening. Auto-resume restarted the mic while the old audio tap was still installed. The tap is now released when the interruption begins and cleared before every start.

### Added (build 9)
- **Auto-resume:** when a call, Siri or another app (e.g. a voice assistant) takes the mic, OpenMic checks every 5 s and resumes on its own as soon as the mic is free. It asks for a tap only after 30 minutes.
- **Gap markers:** "Paused 2:14–2:31 PM (call)" on Today and inside a conversation's transcript, for any pause you didn't ask for (call, another app, audio device change, iOS closing the app).
- **"Listening stopped" alert:** a safety-net notification that fires if listening has been off for 3 minutes without you stopping it, including when iOS closes OpenMic.

- **Mic switch (iPhone or AirPods):**
  - The listening bar shows the mic in use as plain grey text. Press and hold the bar to pause or switch mics.
  - The Live Activity puts the same buttons on the Lock Screen and in the Dynamic Island.
  - Control Center gets an "OpenMic Mic" control.
  - AirPods use full-bandwidth recording where supported. Capture falls back to the iPhone mic when AirPods disconnect.

### Changed (build 9)
- Speaker labeling runs in 10-minute windows and matches voices across them, so memory stays about 40 MB however long a conversation runs (was about 230 MB per hour, capped at 1 hour).
- Audio is written as crash-safe ADTS AAC and saved every 60 s. Clips cut off when iOS closes the app are recovered at the next launch.

### Fixed (build 8)
- Ask: passages are stored even when the on-device embedding model returns nothing, and ranked by keywords. Launch re-indexes conversations that had no passages, so key points like "A party for Alex is scheduled at 4:30" are searchable ("Searched 0 conversations" bug).
- Summaries say "You" instead of "Me" ("You are reminded to do laundry"); existing summaries are rewritten once.
### Added
- **Transcript editing (the transcript is the source of truth):** tap a line to fix it, tap a name to change who said it. The original text is kept with Revert. An "Update summary" banner regenerates the summary while keeping pins, edits and to-do state.
- **Source links:** summary sentences (subtle dotted underline), key points and to-dos jump to the lines they came from, highlight them with an inline Edit button, and offer "Back to summary".
- **Direct edits:** pin or edit summary sentences and key points; edit, reassign, tag, date or delete to-dos.
- **Learned words:** a word corrected twice becomes a transcription hint (SpeechAnalyzer contextual strings). Manage in Settings.
- **To-dos tab:** smart lists (Mine, Waiting, Upcoming, Done), group by date, person, conversation or place, tag filter, swipe to complete, snooze, reassign or delete.
- AI-extracted due dates and suggested tags (Work, Personal, Follow-up, Errand).
- Reminders-style completion: the circle checks with a light haptic, the row slides into Done after about a second, with an Undo toast.
- **Apple Reminders sync** (opt-in): your own to-dos go to an "OpenMic" list; completion syncs both ways.
- Today's tiles are tappable: **Conversations today** opens Library filtered to today, **My open to-dos** opens To-dos › Mine, and **Talk time today** opens Insights. Insights shows today and all-time talk time, a 7- or 30-day chart, and time by person or place.
- **Smarter Ask:**
  - Searches summaries, key points and to-dos too.
  - Built-in lookups for to-dos, counts, people and talk time cover every stored conversation.
  - Understands "last Tuesday", "in March", "2 weeks ago", "last month" and "past 10 days".
  - Filters by person ("What did Maya say…").
  - Follow-up questions keep context.
  - Shows what was searched ("Searched 12 conversations · last week").
- **Retention keeps what matters:** old transcripts are removed on schedule, but summaries, key points and to-dos stay searchable.
- **Compact search index:** int8 embeddings, about 4× smaller and faster. Existing indexes are converted once.
- **Speak to ask** (Settings › Ask, off by default): tapping the Ask field starts on-device dictation with live text. The question sends itself about 1.5 s after you stop talking. Cancel or switch to the keyboard at any time. Background listening pauses while you ask. In typing mode, a mic button dictates once.
- **Places redesign:** each pin is one Place, grouping conversations within about 100 m. Pins show a count badge and grow with activity.
  - Names are picked automatically: Home or Work from when you talk there, Gym from the place name, otherwise the point of interest or address. Renaming a place applies to every conversation there.
  - Zoomed out, nearby places cluster ("3 places · 87"). You can filter by time (Today, Week, Month, All) and by person, and switch between Map and List. List ranks places.
  - A place's sheet groups its conversations by day and has search. From there you can rename the place, change its area size, merge it with a nearby place, or move a conversation to a new place. Everything stays on device.
- All-time talk time is kept in a small ledger that survives the 30-day cleanup.
### Fixed
- "My to-dos" showed 0: it only counted today's conversations, and to-dos from earlier builds weren't converted. It now counts all your open to-dos. Older conversations are upgraded at launch (with dates read from the to-do text), and renaming a speaker moves their to-dos to the new name, so naming yourself "Me" makes them yours.
### Changed
- Settings moved from the tab bar to a gear button on Today, Library, Places and To-dos.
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
