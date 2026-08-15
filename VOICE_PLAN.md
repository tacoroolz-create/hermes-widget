# Hermes Voice Assistant — Build Plan

A plan for turning the Hermes widget's voice mode into a hands-free, always-listening
assistant in the style of an Alexa/Google speaker, leaning on software macOS already
ships. Written to hand to a coder; each feature notes complexity and the skill level
it needs.

## Where things stand today

The widget already has a real always-on voice mode, all Apple-native:

- **Wake word** ("Hey Hermes", user-changeable) via Apple's on-device `SFSpeechRecognizer`
  — nothing leaves the machine.
- **Microphone choice** — any input, including a Bluetooth mic, via `AVCaptureSession`.
- **Speaker choice** — replies can be routed to a specific output device.
- **TTS replies** via `AVSpeechSynthesizer`, with optional Voicebox (custom voice server).
- **A pause knob already exists**: `endOfSpeechDelay` (default 1.4 s) decides how long a
  silence ends your command, adjustable in the voice settings panel.
- A noise floor, a live level meter, and self-muting while she speaks.

So most of this plan is *extending* a working system, not building one.

---

## Feature 1 — Comfortable speaking cadence

**What you want:** wake word, then room to speak at your own pace without being cut off.

**Approach (mostly tuning, some logic):**
1. The end-of-speech timer already resets every time a new word arrives, so a long
   sentence isn't cut mid-flow — only a long *pause* ends it. The fix for comfort is
   raising `endOfSpeechDelay` (try 2.5–3 s) and making the default friendlier.
2. Add a **"still with you" earcon** — a soft tick when the wake word lands and a
   different tone when she stops listening, so you can hear the window without watching
   anything. (`NSSound`, two short files.)
3. Add optional **explicit end phrases**: saying "over" / "go ahead" sends the command
   immediately, and "hold on" freezes the timer until you speak again. This removes the
   pressure entirely — the timer becomes a fallback, not the deadline.
4. Optional: a longer grace period *before* the first words (some people pause after the
   wake word to think) — a separate "thinking gap" of ~5 s before the normal delay kicks in.

**Complexity: Small.** A competent junior/mid Swift dev; 1–2 days. All changes live in
`Voice.swift`.

---## Feature 2 — Playing nicely with music / podcast apps

**What you want:** Hermes coexists with Music, Podcasts, Spotify, etc. — ducking or
pausing them when she listens/speaks, and controlling them by voice.

**Approach (native tools):**
- **Pause/resume on wake:** simulate the system media key (`NX_KEYTYPE_PLAY` via a
  `CGEvent`/`IOHIDPostEvent`) — this is exactly what headphone buttons do, and every
  media app honors it. Pause when the wake word lands, resume after the reply finishes.
- **App-specific control** ("skip this track", "what's playing"): AppleScript via
  `NSAppleScript`/`osascript`. Music and Spotify both have rich AppleScript dictionaries
  (`tell application "Music" to next track`, `name of current track`, etc.). Podcasts is
  weaker scriptable — the media key covers play/pause/skip there.
- Alternative for ducking rather than pausing: set the app's volume via AppleScript
  (`set sound volume of application "Music" to 20`) and restore after.

**Caveats to tell the coder:** simulating media keys needs no special permission;
AppleScript control of another app triggers a one-time Automation permission prompt per
app (normal, fine). Spotify must be the desktop app, not the web player.

**Complexity: Medium.** Mid-level dev comfortable with AppleScript bridging; 2–4 days
including per-app quirks.

---

## Feature 3 — True background operation

**What you want:** voice keeps running with the sprite/window hidden, and the wake word
does *not* pop the visual up.

**Approach:** The app is already a menu-bar app and voice already runs independent of
the windows. What's needed:
1. A preference: **"Voice replies only — don't show windows on wake."** Today the wake
   word makes the sprite react and replies may open the bubble/chat; gate those behind
   the preference. (The reply is still logged in the chat window for later reading.)
2. Verify nothing in the pipeline requires a visible window (it shouldn't — capture and
   synthesis are windowless).
3. Add **Launch at Login** (`SMAppService.mainApp.register()`, one call on modern macOS)
   so the assistant is simply always there after a reboot.

**Complexity: Small.** 1–2 days, junior/mid.

---

## Feature 4 — Spoken commands for menu actions

**What you want:** "Hey Hermes, switch to Claude" instead of clicking menus — spoken
slash-commands.

**Approach:** Before a command is sent to the AI backend, run it through a small intent
table: exact/fuzzy phrase → existing menu action. The actions already exist as menu
selectors (toggle voice, switch backend, change character, open settings…), so this is a
dictionary and a match function, not new capability. Phrases like:

| You say | Happens |
|---|---|
| "switch to Hermes / Claude" | backend swap (existing menu action) |
| "go quiet" / "come back" | hide/show windows |
| "stop talking" | cancel current TTS |
| "read me …", "play …", "set an alarm …" | route to features 5, 7, 8 below |

Anything that doesn't match an intent falls through to the AI as a normal message —
so there's nothing new to memorize; the commands are a fast path, not a gate.

**Complexity: Small–Medium.** 2–3 days mid-level, mostly deciding the phrase list and
wiring each action. Grows naturally as later features add verbs.

---

## Feature 5 — Read my files aloud, with bookmarks

**What you want:** "read me that file", pause, and resume later where you left off —
an audiobook mode for your own text files.

**Approach (all native):**
1. A **Reader** module that feeds a text file to `AVSpeechSynthesizer` paragraph by
   paragraph (the current voice path caps utterances at 1200 characters, so chunking is
   required anyway — chunk on paragraphs and queue them).
2. Track the current paragraph index as it reads; on "pause" or "bookmark", persist
   `{file path → paragraph index}` to a small JSON file. "Resume" / "continue my book"
   reopens at the saved spot. Bookmarks survive restarts for free.
3. Voice verbs (via feature 4): *read, pause, resume, back up, skip ahead, bookmark this*.
4. File selection: "read the file I have open" is fragile; simpler and hands-free-friendly
   is a **Reading List folder** — anything dropped in `~/HermesReading/` is offerable by
   name ("read me widget notes"). Start there; add a file-picker path later if wanted.
5. Formats: plain text and Markdown first (the plain-speech scrubber already exists in
   `Voice.plain`). PDFs can come later via `PDFKit`'s text extraction — note it as phase 2.

**Complexity: Medium.** Mid-level dev, 4–6 days. The synthesis and persistence are easy;
the polish (natural pause points, resume mid-paragraph, interaction with normal chat
replies wanting the voice) is where the time goes.

---

## Feature 6 — Sound effects instead of emoticons

**What you want:** when a reply carries an emote, hear a sound rather than the
synthesizer saying "smiley face".

**Approach:** The app already maps replies to sprite expressions (happy, sad, thinking…).
Reuse that same mapping: expression → short sound file, played via `NSSound` before or
under the spoken reply. Strip emoji from the spoken text in `Voice.plain` (they're
currently spoken by the synthesizer). A folder of eight ~1-second sounds, one per
existing expression, and characters could later ship their own sets alongside their
sprites.

**Complexity: Small.** 1–2 days junior/mid, plus finding/making sounds you like
(freesound.org, or Apple's own system sounds in `/System/Library/Sounds` to start).

---

## Feature 7 — Alarms, timers, and scheduled briefings

**What you want:** "wake me at 7", and a morning briefing at a set time — cron by voice.

**Approach:**
- **In-app scheduler, not system cron.** The app already runs at all times (feature 3
  makes that stick with Launch at Login), so a scheduler inside the app — a JSON file of
  `{time, repeat, action}` entries checked by a timer — is simpler and more capable than
  `launchd` plists, and it can *speak*, which a cron job can't easily do.
- Actions a schedule can hold: play an alarm sound until you say "stop"; speak a fixed
  phrase; or **send a prompt to the AI backend and speak the reply** — that last one *is*
  the morning briefing ("summarize my day: weather in \<city\>, top headlines…"), and the
  briefing content becomes a prompt you can edit rather than code.
- Voice verbs: *set an alarm for…, set a timer for…, cancel the alarm, what alarms are set.*
  Parsing "7 a.m. tomorrow" is the fiddly part — keep the grammar small (times, "in N
  minutes", weekdays) rather than attempting natural language in full; unmatched requests
  fall through to the AI, which can be taught (via its system prompt) to call the
  scheduler with a structured command.
- One real-world note: the Mac must be awake to fire. Schedule a wake with
  `pmset repeat wakeorpoweron` or `IOPMSchedulePowerEvent`, or (simplest) note that the
  machine should not be set to sleep — decide with the coder.

**Complexity: Medium.** Mid-level, ~1 week including time parsing and the sleep/wake
question.

---

## Feature 8 — Web radio by voice

**What you want:** "play some jazz radio", "next station", "find me a blues station".

**Approach:**
- **Playback is trivial natively:** `AVPlayer` plays internet radio stream URLs directly.
  No app, no account.
- **Station directory:** [radio-browser.info](https://www.radio-browser.info) — a free,
  keyless, community API of ~50,000 stations, searchable by name/genre/country with one
  HTTPS GET. "Find me a blues station" → query → read the top few names aloud → "play the
  second one".
- Keep a local favorites list (JSON) so "play my jazz station" is instant and offline of
  the directory.
- Voice verbs: *play \<station/genre\>, next station, stop the radio, save this station,
  what's playing.* Radio obeys the same ducking rules as feature 2 (pause while she
  listens/speaks).

**Complexity: Medium.** Mid-level, 3–5 days. The one external dependency in this whole
plan is the radio-browser API, and it's free and optional (favorites work without it).

---

## Cross-cutting: the always-on Bluetooth mic

Worth a paragraph for the coder because it shapes everything: when a Bluetooth headset's
*microphone* is used, macOS drops the whole device to the low-quality hands-free profile.
The current app already lets input and output be different devices — the comfortable
setup is a **Bluetooth mic in, speakers/other device out**, or a USB/built-in mic with
Bluetooth speakers. The coder should test wake-word reliability on the actual mic you'll
use and tune the noise floor against it (the live meter for this already exists).

## Suggested build order

| Phase | Features | Why first |
|---|---|---|
| 1 | 1 (cadence), 3 (background), 6 (sounds) | Small, immediate comfort wins; no new subsystems |
| 2 | 4 (spoken commands) | The verb router every later feature plugs into |
| 3 | 5 (file reader), 2 (media apps) | Biggest daily-use payoff |
| 4 | 7 (scheduler), 8 (radio) | Standalone modules on top of the verb router |

## Who to hire

One **mid-level macOS/Swift developer** covers all of it. The codebase is small
(~3,600 lines of Swift), well-commented, and already solves the hard audio problems
(device routing, on-device recognition, self-muting). The only senior-flavored areas are
the media-key/audio coexistence work in feature 2 and the sleep/wake question in
feature 7 — a mid dev can handle both with a day of research each. No external
services, accounts, or paid APIs are required anywhere in the plan; the single optional
network dependency is the free radio-browser directory.

Rough total: **4–6 weeks** of one developer's time for everything, with phase 1
delivering noticeable comfort in the first week.
