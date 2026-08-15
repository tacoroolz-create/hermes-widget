# Hermes Widget

A macOS desktop pet for the Hermes Agent. The full-body sprite lives on your
desktop playing its idle animation; clicking her opens the PS1 chat beside her;
when she has something to say while the chat is closed she puts up a speech
bubble. Menu bar only — no Dock icon.

Built from `WIDGET_HANDOFF.md`. This document covers what shipped, including the
places where the handoff's plan met reality and lost.

---

## Build and run

Needs the Xcode **Command Line Tools** (not full Xcode) and Python 3.

```bash
./build.sh run
```

That compiles `Widget/Sources/*.swift` with `swiftc`, assembles
`build/HermesWidget.app` by hand, ad-hoc signs it, and launches it. There is no
Xcode project — it is one binary plus a folder of resources, which `swiftc` and
`cp` already know how to make.

She appears bottom-right of the main screen. Everything else is on the menu bar
icon (or right-click her): show/hide the chat and the sprite, sprite size, reset
position, reload, open the chat in a real browser, launch at login, quit.

`build.sh` with no argument builds without launching.

---

## How it fits together

```
┌─ Sprite window ────────┐      ┌─ Chat window ──────────────┐
│ borderless NSWindow    │      │ WKWebView                  │
│ CALayer + contentsRect │◄────►│   index.html?widget=1      │
│ CAKeyframeAnimations   │ IPC  └────────────────────────────┘
└────────────────────────┘                    │
      │            ▲                          ▼
 NSStatusItem   PushClient ◄──────────  serve.py (child proc)
                (SSE)                         │
                                              ▼
                                       Hermes API :8642
```

**The chat window is not a fork of the web app.** It loads this repo's own
`index.html` with `?widget=1`. In that mode `app.js` routes expressions over
`window.webkit.messageHandlers.sprite` instead of swapping a CSS class, and
`style.css`'s `body.widget` block hides the portrait frame and the DOM body
sprite. One codebase, two shells — cherry-picking between this repo and the web
app stays trivial, and the 1215 lines of PS1 chrome were never touched.

`serve.py` runs as a child process on a kernel-assigned free port (**not** 8766
— your own `python3 serve.py` may be running, and it serves the other checkout's
files, which have no widget mode in them).

| File | What it owns |
|---|---|
| `Widget/Sources/Sprite.swift` | Geometry, artwork, the idle cycle and the 8 reactions |
| `Widget/Sources/SpriteWindow.swift` | The transparent window, drag/click, layers |
| `Widget/Sources/ChatWindow.swift` | The web view, the bridge, positioning |
| `Widget/Sources/BubbleWindow.swift` | The "Hey" bubble |
| `Widget/Sources/PushClient.swift` | The always-awake `/api/push` listener |
| `Widget/Sources/ProxyProcess.swift` | Spawning and reaping `serve.py` |
| `Widget/Sources/Voice.swift` | "Hey Hermes", and reading her replies out loud |
| `Widget/Sources/AudioDevice.swift` | The microphone and speaker lists |
| `Widget/Sources/Hotkey.swift` | The ⌥Space summon |
| `claude_backend.py` | The Claude Code CLI as an alternative agent |

---

## Reaching her without looking for her

The premise of the app is not having to find a window, so there are four ways in
and none of them is "go and locate the sprite":

- **⌥Space, from anywhere.** Shows the chat and focuses the box; pressing it
  again while she is frontmost hides it. Carbon's `RegisterEventHotKey`, not an
  `NSEvent` global monitor — the monitor needs Accessibility permission and this
  needs none. If another launcher already owns ⌥Space the registration fails,
  the menu quietly stops advertising the shortcut, and everything else still
  works.
- **Click the sprite**, or the menu bar item.
- **Say "Hey Hermes"** (or whatever wake word you set) with Voice Chat on. She
  pulls a surprised face the moment
  the wake word lands, so you know you were heard before you finish the sentence.
- **Drop a file or a folder on her.** A folder sets the working directory; a
  file drops its path into the message box, ready to be a sentence.

---

## Proactive push

The agent can speak first. Anything that can reach the proxy POSTs a message and
it arrives as if she had just said it — bubble included:

```bash
curl -X POST http://127.0.0.1:8766/api/push -d '{"text":"tests are green"}'
```

`GET /api/push` is the SSE side of the same endpoint; `POST` fans out to every
listener and reports how many got it. Unauthenticated on purpose: it binds to
loopback and says nothing anyone with a local shell could not already say.

The widget's port is assigned at launch, so for scripting the widget
specifically, use **Open in Browser** from the menu to see which port it got.
The example above is the port a hand-started `serve.py` uses.

This is the answer to handoff §7 Q1 — rather than blocking on how Hermes
originates an unprompted message, the widget exposes a channel that any hook,
cron job or `curl` can drive. Wiring Hermes into it is a one-line integration on
the Hermes side, not a project.

---

## Voice

**Voice Chat** in the menu turns it on (off by default, remembered across
launches). Say "Hey Hermes", then the message; about a second and a half of
silence ends it. The reply is spoken back. **Voice ▸** picks from the macOS
voices installed for your locale and previews each one as you choose it.

**Wake Word…** changes what she answers to. The phrase is this app's own — no
part of macOS knows it — so it can be anything the recogniser hears reliably;
two or three distinct words work best. Its last word is matched on the first
four letters, because the recogniser spells a name a dozen ways ("Hermes",
"Hermès", "Herme's"). Blank restores "hey hermes".

Both halves are the system's: `Speech` for recognition, `AVSpeechSynthesizer`
for playback. No key, no service, no dependency.

Recognition is **on-device only** — `requiresOnDeviceRecognition = true`, and
voice mode refuses to start rather than fall back. A wake word means a
microphone open all day; the server recogniser would mean streaming the room to
Apple all day, and it cuts a task off after about a minute anyway. If the model
is not installed for your language, add it under System Settings ▸ Keyboard ▸
Dictation.

Two things worth knowing:

- **A spoken command opens the chat window.** Not politeness — WebKit suspends a
  page whose window has never been on screen, so a hidden page would queue the
  message instead of sending it. Same constraint that moved push into
  `PushClient`.
- **The microphone is deaf while she talks**, otherwise she transcribes her own
  reply and answers herself. The recognition task is restarted when she stops.

Speech goes in as if typed: `send()` fills `#input` and calls `requestSubmit()`,
so slash commands, history, streaming and the expression scan all behave exactly
as they do from the keyboard.

The wake-word parser and the markdown-to-speech strip are pure functions with a
check next to them:

```bash
./tools_test.sh
```

---

## Tests

```bash
python3 test_serve.py             # proxy, config detection, push framing
python3 test_claude_backend.py    # stream translation, against recorded traces
python3 test_claude_lifecycle.py  # process lifecycle, against a stub CLI
python3 test_security.py          # the cross-site and Host guards
python3 test_direct_backend.py    # BYOK routing and the Anthropic translation
python3 test_user_characters.py   # the user-character merge and its path guard
node    test_commands.js          # the slash command table
```

Or `./tools_test.sh` for all of them plus the Swift ones.

None of them need the network, a key, or a running agent. `test_security.py`
and `test_user_characters.py` start a real server on a spare port; the rest are
offline.

---

## Three backends

She can be answered by the Hermes Agent, by Claude Code, or by a provider you
bring a key for. **Hermes is the
default and stays the default** — with no environment set, nothing about this
feature is reachable, and `_proxy()` is the same function it was before it
existed, plus one `if` at the top.

Switch from **Backend ▸** in the menu, or type `/backend claude` in the chat.
Both post to `/api/backend`; there is one mechanism with two front doors,
because a menu holding its own opinion would be a second source of truth and
the two would disagree the first time either was used alone.

Each backend keeps its own transcript, so switching clears the window. The
model choice is remembered per backend — `hermes-agent-large` means nothing to
Claude Code, and the reverse.

### Profiles

On the Hermes side, **Profile ▸** (or `/profile <name>`) chooses *which* Hermes
answers. A profile is a whole home directory — `~/.hermes` for `default`,
`~/.hermes/profiles/<name>` for the rest — with its own `config.yaml`, its own
`.env`, and its own `platforms.api_server` port. So the switch moves the
upstream, the API key and the model list together; moving any one of them alone
is a 401 or a reply from the wrong agent, and both look like the server being
down.

The port is read from that profile's `config.yaml` rather than configured here,
which is what lets the widget hold one profile while a gateway on `:8642` keeps
working on something else. The roster is whatever directories exist, so a new
profile needs no code change. `HERMES_API_URL` still overrides everything — set
it and the port stops following the profile.

Nothing starts a gateway for you. Switching to a profile that has none reports
the refused connection and the command that fixes it.

### How it runs

One `claude -p` process for the life of the widget, fed stream-json on stdin:

```
app.js  ──POST /v1/chat/completions──▶  serve.py  ──stdin──▶  claude -p
        ◀──────OpenAI SSE deltas──────            ◀─stdout──  (stream-json)
```

Not one process per message. A cold start costs over a second and replays
every `SessionStart` hook; a warm second turn skips all of it, measured.

`StreamTranslator` converts between the two wire formats. Three things about
the CLI's output would break a parser written from a guess, and all three were
found by recording a real run rather than reasoning about it:

- **One reply is many assistant messages.** The agentic loop emits
  `message_start`/`message_stop` per tool round-trip, and the block `index`
  restarts at 0 each time. Ending the completion on `message_stop` truncates
  the reply at the first tool call; reusing `index` collides tool calls from
  different turns into one.
- **Every reply arrives twice**, once as `stream_event` deltas and once as a
  whole `assistant` message. Translating both doubles every word.
- **`thinking` and `signature_delta` are not reply text.** The signature is an
  opaque crypto blob and renders as garbage in the chat.

`tests/fixtures/*.jsonl` are the actual recorded traces, and the tests replay
them, so this stays caught if the format moves.

Conversation state lives in the CLI's own session file on disk. Leaving the
claude backend stops the process but keeps the session id, so coming back
`--resume`s the same conversation — across a backend round trip, a widget
restart, and a reboot.

### Configuration

| Variable | Default | What it does |
|---|---|---|
| `HERMES_BACKEND` | `hermes` | Which agent answers at launch |
| `HERMES_CLAUDE_CWD` | `~`, or the last folder picked | Where the CLI is allowed to work |
| `HERMES_CLAUDE_PERMISSION_MODE` | `bypassPermissions` | How much it may do unattended |
| `HERMES_CLAUDE_TIMEOUT` | `600` | Silence, in seconds, that counts as wedged |

#### The working folder

It used to default to the directory `serve.py` sits in. In a checkout that is
the repo, which reads sensibly — but the widget's `serve.py` lives *inside the
app bundle*, so the agent worked on a throwaway copy of the app's own web assets
that the next `./build.sh` deletes, and could not see a single thing anyone
installs a desktop agent for. It is home now, and there are three ways to move
it without touching a terminal:

- **Menu bar ▸ Working Folder…** — a folder picker, remembered across launches.
- **Drop a folder on the sprite** — the same thing, in one gesture.
- **`/cwd <path>`** in the chat.

All three go through `POST /api/backend {"cwd": …}`, which validates the path
and restarts the CLI. The session id is dropped deliberately: it resumes into
the directory it was created in, so carrying it across a move would reopen the
old conversation somewhere it no longer means anything.

### The security posture, stated plainly

`bypassPermissions` means she runs tools without asking. During development,
locating one file cost a `find /` across the whole filesystem — that is the
normal shape of this mode, not a malfunction.

The working directory is **pinned, not inherited**. A `.app` launched from
Finder starts wherever Finder feels like, and "wherever" is the wrong answer
for a process with these permissions.

Loopback is not a security boundary. Every page in every tab can reach this
server, and a `text/plain` body is a CORS simple request that needs no
preflight — so before the guards existed, any site you visited could switch
the backend and hand a prompt to an agent with permission checks bypassed. That
was reproduced, not theorised.

Two guards, both with tests that were confirmed to fail without them:

- **Cross-site**: a foreign `Origin`, or `Sec-Fetch-Site` that is not
  `same-origin`/`none`, is refused on anything with a side effect.
  `same-site` is not accepted, because ports do not distinguish a site and any
  other localhost port would qualify.
- **Host**: same-origin GETs carry no `Origin`, so the first guard cannot see
  them, which left DNS rebinding able to read the working directory, the
  permission mode, and anything behind `GET /v1/*` using the injected Hermes
  key. A browser cannot forge `Host`.

An absent `Origin` is still allowed. That is curl and the widget's own Swift,
and a local shell could run the command itself anyway, so refusing it would
cost the documented `curl /api/push` workflow and buy nothing.

**None of this makes `bypassPermissions` safe.** It closes the doors that were
found. The mode itself is a deliberate choice, and it is what turns any
remaining bug in this widget into a serious one.

### Slash commands

One table, one entry per command, exact lookup:

```
/help          List the commands available right now  (also /?, /commands)
/new           Clear the conversation and start fresh (also /clear, /reset)
/backend       Show or switch which agent answers
/character     Show or switch the on-screen character (also /char)
/cwd           Show or change the working folder      — Claude only (also /folder)
/model         Show or change the current model       — Hermes only
/learn         Load a skill into the agent session    — Hermes only
```

This replaced a prefix matcher that resolved any unique abbreviation, so `/n`,
`/ne` and `/new` were three strings meaning one thing and nothing named the
real command. `/help` and the footer hint are both generated from the table, so
neither can drift from what exists. Commands declare which backends they apply
to rather than failing oddly on the wrong one.

Unknown slashes still fall through to the backend — that is what keeps Claude
Code's own `/compact` and `/cost` working.

---

## Shipping it to somebody else

Six things stood between "runs on my Mac" and "somebody else can install this".

### Signing, which is really the permissions story

The microphone permission used to come back after every rebuild. That is not a
bug in the voice code — TCC remembers a grant against the app's *code
signature*, and an ad-hoc signature (`codesign -s -`) has no identity. Its
designated requirement is the cdhash, which changes when any byte of the binary
does, so every build was a brand new app as far as macOS was concerned.

```bash
./tools_signing_setup.sh
```

Creates a self-signed code-signing certificate called `Hermes Widget Dev` in the
login keychain, once, without sudo. `build.sh` finds it automatically and the
designated requirement becomes identity-based:

    designated => identifier "com.clockworkwellness.hermes-widget"
                  and certificate leaf = H"4f311b..."

Stable across rebuilds, so the grant survives. `CODESIGN_IDENTITY` overrides it
for a real Developer ID. The hardened runtime is on, with
`Widget/Hermes.entitlements` — audio input, and library validation off so
Sparkle's framework can load.

The app is deliberately **not sandboxed**: it launches `serve.py`, reads the
folder you point it at and drives the media keys, none of which survive the App
Sandbox. That rules out the Mac App Store; distribution is a notarised DMG.

### Anything the user made lives outside the bundle

`~/Library/Application Support/Hermes/characters/`. The bundle is replaced
wholesale by every build and every Sparkle update, so nothing written there
survives — fine when the roster was four characters that shipped, not fine the
moment somebody can add their own.

`Support.swift` owns the path. The roster in `Character.swift` is now bundled +
user, with the bundled one winning a name collision. serve.py serves the user
half under `/user-characters/`, which is the one place in the server where URL
text becomes a filesystem path outside the document root — `translate_path`
resolves and confirms containment, and `test_user_characters.py` is mostly that
guard.

app.js needed no changes: serve.py intercepts `/characters.json` and returns the
merged roster, so both front ends read one manifest that has two halves.

### Bring your own key

`direct_backend.py`, and a third value for the backend switch. Three kinds:

| kind | what it is | key |
|---|---|---|
| `ollama` | `127.0.0.1:11434/v1`, auto-detected | none |
| `openai` | anything speaking OpenAI chat-completions — OpenAI, OpenRouter, Groq, Together, LM Studio | yes |
| `anthropic` | the Messages API | yes |

Only `anthropic` is real work; the other two are a pass-through with a key
attached, because the page already speaks that wire format. The Anthropic half
rewrites both directions — system messages hoisted out of `messages`, a
`max_tokens` supplied because the page sends `0` for "no limit" and Anthropic
requires one, adjacent same-role turns merged, and the SSE stream translated
event by event back into OpenAI chunks. `AnthropicStream` buffers partial lines
because a 4 KiB socket read lands mid-event routinely, and emits a terminating
`[DONE]` even when the provider hangs up early — without it the page's reader
never resolves and the chat sits on a spinner forever.

The key is in the **Keychain** (`Keychain.swift`), never in UserDefaults, and
reaches serve.py through the environment of a child process rather than through
argv or a file. `/api/direct` changes it at runtime so the settings pane does not
cost a restart. Base URL, model and key are all stored per kind, so switching
providers and back does not mean pasting the key again.

### First run

`Onboarding.swift`, three panes: who she is, what she thinks with, whether she
may listen. It is also the settings window afterwards — "Set Up Model…" opens
the same object at page two with the buttons reading "Done".

The voice pane exists to put the explanation *before* the system prompt. A
desktop pet that asks for the microphone cold reads as spyware, and the honest
answer — recognition is on-device, only the words after the wake phrase are
sent, macOS shows an orange dot the whole time — is the reassuring one.

### Making a character from inside the app

`tools_build_char.py` already turned one hero render into a whole character. It
needed one line to be usable here: `HERMES_CHARACTERS_DIR` overrides where it
writes, so the app points it at Application Support instead of the checkout.

Character ▸ **New Character from Image…** runs that script with a file picker in
front of it and writes a `character.json` beside the artwork. **Import** and
**Export Character Folder** are a directory copy in each direction — a character
pack is just that folder, so there is no archive format to invent. Names are
slugged down to `[a-z0-9-_]` rather than escaped, because they become both
directory names and URL path components.

### Updates

Sparkle 2.9.5, fetched by `build.sh` into `Vendor/` rather than committed — 15MB
of framework that one curl reproduces from a tagged release. `-D HAS_SPARKLE` is
conditional, so a checkout with no `Vendor/` still compiles and its "Check for
Updates…" says so honestly.

**`SUFeedURL` ships empty on purpose.** `Updater.swift` never starts the updater
without one, which is the difference between "no updates configured" and a
network error dialog on every launch. To turn it on: `Vendor/bin/generate_keys`,
paste the public half into `SUPublicEDKey`, put the appcast address in
`SUFeedURL`, then:

```bash
./tools_release.sh 1.1              # DMG in dist/, appcast signed
./tools_release.sh 1.1 --notarize   # also notarise (needs a Developer ID)
```

The version bump is a targeted regex and not PlistBuddy, which rewrites the
whole file from its parsed form and throws away every comment — and Info.plist
is where the Sparkle setup is documented.

---

## Three things the handoff got wrong

Documented because each one cost real time to find.

### The pixel-shudder really does evaporate (§4.1 — confirmed)

The handoff predicted `CALayer.contentsRect` would delete the web app's
exact-pixel-offset hazard, and called it "measurable rather than theoretical".
It is. Sampling 28 frames of the running idle animation, the only pixels that
differ between frames are a **26×7 region at her eyes**. Body diff: zero pixels.
The CSS version had to pin every frame to an exact pixel offset to get that.

### `flustered.png` was mis-registered, and the fix needed a rescale (§4.2)

Confirmed as a mis-crop, not a deliberate pose — she is in the same standing
pose as neutral, just drawn ~19% smaller and off-centre in the same canvas
(handoff §7 Q2, answered). The fix aligns on the **feet**, not the alpha bbox —
happy and surprised have their arms out, so bbox centre-x is not body centre-x.
The other six states were left alone: `thinking` and `happy` have taller bboxes
because of a raised hand and a kicked leg, which is pose extent, not
misregistration. `body_sprites/flustered.orig.png` is the pre-fix original.

The one-shot script that did it (`tools_register_sprites.py`) has been deleted —
`tools_build_char.py --state` does the same registration generically, for any
character, and the fix it was written for is applied and committed.

### A hidden WKWebView goes to sleep — so the page cannot own push

This is the one that changes the architecture, and the handoff could not have
known it.

WebKit suspends a page whose window has never been on screen. Measured: about
five seconds after load, timers stop and SSE events queue silently. The server
happily reports `delivered: 1` while the page never runs a line. Everything
resumes the instant the window is ordered front.

That breaks the handoff's Phase 3 plan exactly where it matters — an idle hidden
chat window is *precisely* the state a proactive message exists to interrupt.

A page doing active work stays awake, though: a full chat completion streams to
completion with the window hidden the whole time (verified — `thinking` →
`excited` → the complete reply). So the split is:

- **Reply-while-hidden** still comes from the page over the sprite bridge. The
  page is busy streaming, so it is awake.
- **Proactive push** moved into `PushClient.swift`. The host process never
  sleeps. It shows the bubble itself and injects the message into the page,
  which replays it whenever it next wakes.

In browser mode the page keeps its own `EventSource` — there is no host there.

A second bite from the same area: `/api/push` now serves **HTTP/1.1 with chunked
framing**, unlike every other response `serve.py` makes. `BaseHTTPRequestHandler`
defaults to HTTP/1.0, which has no way to delimit a message inside an open-ended
body. `curl` and Chromium tolerate it; WebKit does not. `test_serve.py` covers
this, and fails if the framing is removed.

---

## What two reviews found in the backend work

The builder does not approve its own work here. Two fresh agents reviewed the
branch with no memory of writing it, and both were asked to break it rather
than bless it. Between them they found eleven confirmed defects. The ones worth
remembering:

### Loopback made a drive-by page into a shell

Covered above. The point worth keeping: the unauthenticated proxy was already
there and had been harmless, because the worst it could do was talk to Hermes.
Adding a shell-capable backend behind an unchanged door turned a nuisance into
remote code execution. **The exposure was created by what was put behind the
door, not by the door.** Nothing about the proxy changed to cause it.

### Every answer came one question late

Abandoning a stream — a page reload, a backend switch — left the rest of that
turn queued in the pipe. The next question read the leftovers and stopped at
the stale `result`, so it was answered with the *previous* question's reply,
and every turn after that stayed one behind for the rest of the session.

The root cause was that the turn lock, the process handle and the session
identity were all the same object. Now: an incomplete turn kills the process
(`--resume` brings the conversation straight back), `stop()` never waits on a
live turn, and a second request is refused rather than queued.

### Two fixes that contradicted each other

The first fix blocked slash commands while she was streaming, to stop `/new`
clearing the page mid-reply. The second fix existed to make `/backend` work
mid-reply — which the first one had just prevented. Both commits were coherent
alone and wrong together.

The resolution was to stop refusing and start cancelling: clearing aborts the
in-flight completion instead of being blocked by it.

### A regression test that passed on the code it was meant to catch

`test_session_survives_stop_and_resumes` exercised `ClaudeProcess.stop()`. The
bug was in `serve.stop_claude()`. The re-review ran every new test against the
pre-fix code and found this one green — it could never have caught the thing it
was named for.

Every regression test in this branch is now checked the same way: **removed the
fix, confirmed the test fails, put it back.** Four of the eight security tests
go green-to-red without the guard; both replacement lifecycle tests fail
against the old behaviour. A test nobody has seen fail is a test nobody has
seen work.

### An orphan that outlived the widget

`start()` swapped the process handle without stopping the old process, so a
transient stdin write failure respawned and abandoned a live agent — running
with permission checks bypassed, holding the working directory, surviving the
app quitting, with nothing left holding a handle to it. Found by the second
review, in the fix written for the first.

---

## What is verified, and what is not

Verified against the running app on this machine: the sprite renders with
per-pixel alpha over the desktop; the idle animation steps with a zero-pixel body
diff; all eight expressions reach the sprite over the bridge and play their
reactions and colour tints; `flustered` lands on the same foot line as the rest;
the bubble appears anchored to her head after 35s of idle; the chat window opens
beside her and flips side at the screen edge; `serve.py` is reaped on both a
clean quit and a `kill -9`.

On the backend work, verified against a running server on this machine: the
default with no environment set is hermes; a real Claude Code reply streamed
through the widget's own SSE format; switching back left the running Hermes
agent answering normally; a backend switch during a live reply completed in
0.60s where it previously blocked until the reply finished; the reproduced
cross-site attack returns 403 on both endpoints; a rebound `Host` returns 421;
the CLI child is spawned and then gone after `SIGTERM`.

**Not verified for the Claude Code backend: real use.** Everything above is a
single machine, short sessions, and a handful of turns. Not exercised at all:

- **A long-running session.** Nothing has run for hours, accumulated a large
  transcript, or hit a context limit. `--resume` is verified across a stop and
  a restart, not across a day.
- **Tool-heavy work.** The agentic loop is covered by one recorded trace with
  three tool calls. A session that edits files, runs a build, or spawns
  subagents has not been watched end to end.
- **Failure of the CLI itself** — a crash mid-tool-call, an expired login, a
  rate limit. The stub covers the *shapes* of dying and stalling; the real
  thing may die in shapes the stub does not imitate.
- **Voice into Claude Code.** Speech goes in as typed text, so it should work
  exactly as it does for Hermes, and that reasoning has not been tested.

**Not verified here: the click itself.** Posting synthetic clicks needs
Accessibility permission this shell does not have — clicking a Finder title bar
did not change focus either, so the events never left. Two things need a human:

1. Clicking her opens the chat, clicking again closes it, and dragging moves her
   without opening it.
2. Clicking a transparent pixel of her window falls through to whatever is
   behind.

Both rest on documented AppKit behaviour and neither has a fallback in place. If
(2) misbehaves, the fix is a global `NSEvent` mouse-moved monitor toggling
`window.ignoresMouseEvents` against the alpha at the cursor — noted in a comment
at the mouse-handling code in `SpriteWindow.swift`.

---

## Still open

- **Signing.** Ad-hoc signed, which is enough for personal use and for
  `SMAppService` to register a login item. Handing it to someone else needs real
  signing and notarization.
- **The Python dependency.** Still spawns `serve.py`, per the handoff's explicit
  "do not do this in v1". `WKURLSchemeHandler` + `URLSession` replaces it in
  ~100 lines when a `.app` that needs no system Python is worth it.
- **The webfont.** The bubble uses a bold monospace; 'Press Start 2P' is loaded
  from Google Fonts by the page and is not available to AppKit. Bundling the
  OFL font would make the bubble match exactly.
- **`bypassPermissions` and the working directory.** The default cwd is the
  repo, which is a development convenience rather than a decision. Anyone
  running this in earnest should set `HERMES_CLAUDE_CWD` deliberately, and
  should reconsider the permission mode — `acceptEdits` or an explicit
  `--tools` allowlist costs one environment variable.
- **Approval UI.** With permissions bypassed there is nothing to approve. The
  tool names do scroll past in the PS1 activity indicator, which is visibility,
  not consent. A real approval prompt in the chat window is the honest version
  and is not built.
- **Two commands with a foot in both worlds.** `/model` and `/learn` are Hermes
  concepts and say so on the claude backend. Claude Code's own `/model` would
  be the natural mapping and is not wired.
