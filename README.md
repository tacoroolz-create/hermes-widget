# Vera Agent

A PS1/Final-Fantasy-styled chat front-end, and a desktop pet that wears it, on
macOS and Linux. Static HTML/CSS/JS plus a small Python proxy — no build step, no
npm, no dependencies beyond the Python standard library.

---

## Quick start — the desktop app

```bash
./tools_signing_setup.sh   # once: stops macOS re-asking for the microphone
./build.sh run
```

She appears bottom-right, and a first-run window asks three questions: which
character, which model, and whether she may listen. Everything after that is on
the menu bar icon. See [WIDGET.md](WIDGET.md).

**What she can think with**, chosen in that first-run window:

| | needs |
|---|---|
| **Ollama** on this Mac | nothing — auto-detected on `127.0.0.1:11434` |
| **Anthropic**, **OpenAI**, OpenRouter, Groq, Together, LM Studio, vLLM | an API key, stored in your Keychain |
| **Claude Code** | the `claude` CLI installed |
| **Hermes Agent** | a Hermes server (the original path — see below) |

## Quick start — the desktop app on Linux

Ubuntu-based distributions (target: Voyager 26.04 LTS). Clone and run — one line,
and it leaves the checkout behind for fixing and updating:

```bash
sudo apt update && sudo apt install -y git && git clone https://github.com/tacoroolz-create/hermes-widget.git ~/vera && bash ~/vera/linux/install.sh
```

Written for someone who has never opened a terminal:
[linux/INSTALL.md](linux/INSTALL.md). For a machine with no GitHub access,
`./linux/make-installer.sh` bundles the lot into one self-extracting ~34 MB
script instead.

**This has never been run on Linux** — it was built and reviewed on a Mac, so
first run will likely need a fix or two.
[linux/TROUBLESHOOTING.md](linux/TROUBLESHOOTING.md) is written for whoever (or
whatever) picks that up on the target machine: layer-by-layer bring-up, the
environment-sensitive surfaces, and the failure modes with their causes.

The Linux build is not a port of the Swift. `serve.py`, `app.js`, `index.html`,
`style.css` and every sprite are already platform-neutral and are reused
byte-for-byte; only the native shell is rewritten, in Python and GTK3. WebKitGTK
exposes the same `window.webkit.messageHandlers` bridge WKWebView does, so the web
app needed no changes at all. Design notes in [linux/PLAN.md](linux/PLAN.md);
remaining work in [linux/FINISH.md](linux/FINISH.md).

## Quick start — the web page on its own

You need **Python 3.8+** and a **Hermes Agent API server** already running
(default `http://127.0.0.1:8642`).

```bash
python3 serve.py
```

Then open <http://127.0.0.1:8766/>.

On first load the skin auto-detects everything it can from the proxy — endpoint,
model list, context window, profile name. If that works you'll see `LINKED` in
the header and you can start typing. If it doesn't, the **CONFIGURATION** panel
opens automatically and tells you exactly what failed.

`serve.py` prints its own diagnosis on startup:

```
Hermes upstream: http://127.0.0.1:8642  (OK — models=['hermes-agent'])
Context length default: 131072
Active profile: default
Vera Agent → http://127.0.0.1:8766/
```

### Why the proxy?

Opening `index.html` directly from disk will *not* work. The browser would have
to talk to the Hermes API cross-origin, which it blocks (no CORS headers), and
you'd have to paste your API key into the browser. `serve.py` serves the page
and proxies `/v1/*` to Hermes on the same origin, injecting the key server-side.

---

## Configuration

Everything is set through the **CFG** button in the header. On the `direct`
backend the panel opens with the PROVIDER cards and a VOICE section — see
[Providers](#providers); the fields in this table sit inside the
**ADVANCED — endpoint, context, prompt, limits** fold, unchanged. Settings are
stored in browser `localStorage` under `hermes-cfg` — they are per-browser, not
shared, and never written back to disk.

| Field | Meaning | Leave blank / default |
|---|---|---|
| **DISPLAY NAME** | Overrides the name on the portrait, header and replies | Blank → the name of the character on screen, else the profile detected by `serve.py`, else `MIA` |
| **API ENDPOINT** | Where chat requests go. Relative path or full URL | `/v1` — routed through the `serve.py` proxy |
| **API KEY** | Sent as `Authorization: Bearer …` | Blank → the proxy injects `API_SERVER_KEY` for you |
| **MODEL** | Model id sent in the request body | `hermes-agent`. The dropdown is a convenience — **the text box below it is what gets saved** |
| **CONTEXT WINDOW** | Token budget used to compute the LVL meter | Detected per model — Ollama's `num_ctx`/trained length, or `200000` on the Claude backend. Edit it and the number sticks to that model |
| **SYSTEM PROMPT** | Prepended as a `system` message | Blank → server default |
| **MAX RESPONSE TOKENS** | Sets `max_tokens` | `0` → no limit sent |
| **SHOW TOOL ACTIVITY** | Shows the tool-use bar while the agent works | On |
| **SHOW TIMESTAMPS** | Timestamps on each message | Off |

Three buttons:

- **TEST** — probes the endpoint and key *currently typed in the form*, without
  saving. Reports `LINK OK · N MODEL(S)` or the exact failure. On success it also
  refreshes the model dropdown from the server. **Use this before SAVE.**
- **SAVE** — applies and persists, then re-probes the link.
- **RESET** — restores defaults (does not save until you press SAVE).

`Esc`, the `X`, or a click outside closes the panel without saving.

### Endpoint normalization

A scheme-less endpoint like `127.0.0.1:8642/v1` would otherwise be treated as a
relative path and 404. It is rewritten to `http://127.0.0.1:8642/v1` on save.
Note that pointing the endpoint straight at Hermes bypasses the proxy, so the
browser needs CORS headers from that server and a key in the API KEY field.

---

## Providers

Six provider cards top the panel on the **direct** backend (bring-your-own-key,
no Hermes): OpenRouter, Ollama Cloud, xAI (Grok), Ollama (on this Mac),
OpenAI-compatible (custom) and Anthropic (Claude). Each card keeps its own key,
base URL and model — switching providers never destroys another provider's
settings.

- **Keys typed into the web panel are stored server-side** in
  `.data/keys.json` (mode 0600, and static serving refuses everything
  dot-prefixed) and are never returned to the page — the card shows
  `HAS KEY` / `NO KEY`, never the key. The desktop widget's keys live in the
  macOS Keychain instead: it marks its POST with `X-Vera-Keychain: 1` and those
  keys stay in the proxy's memory, never on disk.
- **TEST on a card** probes the provider with the key typed in the field (or
  the stored one) *without saving anything* — not to memory, not to disk. The
  provider's own verdict comes back: its 401 wording on a bad key, 502 when it
  can't be reached, 504 when it never answered.
- **The MODEL dropdown is per provider**, fetched live from
  `GET /api/direct/models?provider=…`; the field stays typeable for providers
  that won't enumerate models.

The header gains a **quick switcher** between **CLR** and **CFG** labeled
`LABEL · model` (e.g. `OpenRouter · deepseek/deepseek-chat-v3.1`) — open it and
one click flips the provider, or the model inside it, with zero typing. It only
exists on the direct backend; hermes and claude keep `/model` and `/backend`.

The **VOICE** section below the cards picks the speech engine — System voices
(free), or a Kokoro / Voicebox server from `.data/endpoints.json` — then the
voice itself, and **PREVIEW** speaks a line through it via
`POST /v1/audio/speech`.

### Image generation and monthly budget

**Agent ▸ Generation…** opens the native image settings. **Refresh Models** loads
OpenRouter's current concrete image-output models; the editable combo box also
accepts a model id manually. The default is `google/gemini-2.5-flash-image`, which
is present in the live catalog. The monthly cap defaults to **$5**.

If the native OpenRouter Keychain slot is empty, Vera reuses the existing
`OPENROUTER_API_KEY` in `~/.hermes/.env`, imports it into the Keychain, and never
logs it or copies it into UserDefaults or proxy settings.

OpenRouter's `pricing.image` is token pricing, not a dependable whole-image
estimate. Vera therefore uses the explicit **Reserve per image** setting (default
**$0.50**) before every request, then reconciles completed requests with the
actual `usage.cost`. Failed requests release their reservation; interrupted
pending requests conservatively remain counted. The atomic ledger lives at
`~/Library/Application Support/Hermes/Generation/ledger.json`, with restrictive
permissions, and generated files stay under `Generation/Images`.

Use **/imagine <prompt>** (also **/image**) or say **generate an image of…**.
Vera opens a native image viewer when the file is ready. These explicit requests
always obey the monthly cap but do not use the proactive cooldown.

For conversational images, the existing memory-extraction sidecar can also return
one structured image proposal, so a second post-reply model call is unnecessary.
The hybrid lanes are:

  * **generate** — only high-confidence (0.85+), concrete visual interpretations.
    A 20-hour cooldown and one automatic image per calendar day apply.
  * **offer** — optional/decorative ideas. Vera says “generate that image” to
    accept; offers have a six-hour cooldown.
  * **none** — coding, generic facts, sensitive/private/serious material, real
    people, generic stock decoration, or insufficient visual detail.

Native `GenerationPolicy`, not the model, makes the final frequency decision.
Starting a new turn invalidates old offers and suppresses stale proactive image
delivery. Disable conversational proposals with the Generation panel's checkbox;
explicit image commands remain available.

### Voice permissions and rebuilds

Voice Chat requests Speech Recognition and Microphone access through the normal
macOS APIs; the app cannot grant those permissions to itself. Grant each once,
then leave Voice Chat enabled. The grant is remembered against the stable
`Hermes Widget Dev` signing identity and should survive relaunches and rebuilds.

`build.sh` must sign with `Widget/VeraAgent.entitlements`, including
`com.apple.security.device.audio-input`. A missing entitlement file or a failed
signature is a build failure; the fallback may drop hardened runtime for local
development but must never drop the entitlements. Ad-hoc signing changes identity
with the binary and causes repeated prompts, so `./tools_signing_setup.sh` is the
one-time repair if no stable local identity is available.

### Spotify output and Vera's native player

Spotify search and remote Connect playback still work as before. **Agent ▸ Spotify
Output** defaults to **Active Spotify Device**; **Vera (In-App)** is an explicit
opt-in and never silently falls back to another device.

For in-app playback, create or edit the Spotify developer app to enable Web API
and Web Playback SDK, keep `hermes-widget://spotify-callback` as its redirect URI,
then choose **Agent ▸ Spotify Login…** and reconnect. The `streaming` scope was
added for the SDK, so older logins need this one re-authorization. Premium is
required.

The player window connects to Spotify's Web Playback SDK. Click **ENABLE AUDIO**
once after it reports ready. Voice searches then target the SDK's `device_id`;
if it is offline or not ready, Vera says so instead of starting playback on a
phone. Closing the window hides the controls without intentionally disconnecting
audio; switching back to Active Spotify Device disconnects it.

Native playback commands are **pause/resume the music**, **next/previous track**,
**what's playing**, and **Spotify volume 0–100**. The wake word ducks a playing
SDK track while Vera listens and speaks. She resumes only if that wake actually
caused the pause: deliberately saying **pause the music** cancels the pending
resume, while next/previous commands serialize their SDK operations so resume
cannot overtake the skip. Commands with no spoken reply use the same guarded
release path through `endDuck()`.

`SpotifyPlayerController.swift` owns the dedicated WKWebView and Keychain-backed
token bridge. Tokens never enter HTML, localStorage, or logs. Player connection
state is pure and tested in `SpotifyPlayerState.swift`; `test_spotify_player.js`
checks first-token, refresh, ready, and activation events against a fake SDK.
Actual audio still requires the user's Premium-account listening test.

### `.data/` — what the web panel persists

Created beside `serve.py`; the static server refuses to hand any of it out.

| File | Holds |
|---|---|
| `keys.json` | Keys typed into the web panel, `{provider id: key}`, mode 0600. Web-panel keys only — the widget's Keychain keys never pass through it |
| `direct-state.json` | The non-secret half: the active provider plus each provider's base URL and model. No keys anywhere in it, but it takes the same 0600 — it sits right next to them |
| `endpoints.json` | Speech servers, `{"engines": {"kokoro": "http://…"}}`. **Re-read on every voice/speech call — hand edits go live without a restart** |

Saves take effect without restarting `serve.py`; these files are what bring
them back after one.

---

## Environment variables

Read by `serve.py` at startup:

| Variable | Default | Purpose |
|---|---|---|
| `HERMES_API_URL` | from the active profile's `api_server` port, else `http://127.0.0.1:8642` | Upstream Hermes API. Setting it pins the upstream, and `/profile` then changes everything *but* the port |
| `API_SERVER_KEY` | read from `$HERMES_HOME/.env` | Key the proxy injects |
| `HERMES_HOME` | `~/.hermes` | Where `.env` and `config.yaml` live |
| `HERMES_SKIN_HOST` | `127.0.0.1` | Bind address |
| `HERMES_SKIN_PORT` | `8766` | Bind port |
| `HERMES_PROFILE` | auto-detected | Profile to start on — sets the home, key and upstream port, not just the name |
| `HERMES_CONTEXT_LENGTH` | from `config.yaml`, else `131072` | LVL meter budget when the provider won't say |
| `HERMES_CLAUDE_CONTEXT_LENGTH` | `200000` | Window reported for the `claude-code` backend |

If `API_SERVER_KEY` is missing, `serve.py` still runs and warns. You can supply
the key through the CONFIGURATION panel instead — the proxy forwards a
browser-supplied `Authorization` header in preference to its own.

---

## Slash commands

| Command | Effect |
|---|---|
| `/help` (`/?`, `/commands`) | List the commands available on the current backend |
| `/new` (`/clear`, `/reset`) | Clear the conversation and start a new session id |
| `/backend [name]` | Show or switch which agent answers — `hermes` or `claude` |
| `/character [name]` | Show or switch the on-screen character |
| `/cwd [path]` (`/folder`) | *claude only.* Show or change the folder the agent works in |
| `/profile [name]` | *hermes only.* Show or switch which Hermes profile answers |
| `/model [id]` | *hermes only.* Show or switch the model |
| `/learn <skill>` | *hermes only.* Ask the agent to load a named skill |

Names are exact — a command owns its name and its aliases, and nothing else.
(Prefix matching used to resolve `/mod` and `/ne`, which meant every command had
as many names as it had prefixes and none of them was the real one.)

`Enter` sends, `Shift+Enter` inserts a newline, and `Esc` stops a reply in
progress — as does the send button, which reads **STOP** while she is answering.
On the `claude` backend anything else starting with `/` is passed straight
through, so the CLI's own commands (`/compact`, `/cost`) still work.

The conversation is kept in `localStorage` per backend, so a reload, a relaunch
or a trip through the other backend and back all come back to what was said.
`/new` is what throws it away.

---

## For agents automating this UI

Stable hooks, so you don't have to scrape the DOM by position:

**Server endpoints** (no browser needed):

- `GET /api/health` → `{ok, upstream, detail, proxyAuth}` — is the upstream live?
- `GET /api/skin-config` → `{endpoint, model, contextLength, profile, availableModels, hasKey}`
- `GET /api/models` → `{models, profile}`
- `GET /api/profile` → `{profile, available, upstream, pinned, upstreamOk, detail}`; `POST` the same path with `{"profile": name}` to switch
- `GET /api/context-length?model=<id>` → `{model, contextLength, source}` — `source` is `provider`, `claude`, `cache`, or `default`
- `GET /api/providers` → `{providers, state}` — the provider catalog merged with live per-provider rows (`base`, `model`, `hasKey`, `active`). The provider cards are drawn from this; key material never appears in either half
- `POST /api/direct` with `{"provider", "base"?, "key"?, "model"?}` → files the change under that provider's slot, moves the active pointer to it, and answers the snapshot — never the key. Sent with an `X-Vera-Keychain: 1` header, the key is kept in the proxy's memory only (the widget's Keychain path); without it, the key is persisted to `.data/keys.json`
- `GET /api/direct/models?provider=<id>` → `{models, provider}` — that provider's own model list from its own slot's base and key. The provider's error comes back 502/504 with its own message, an id nobody knows is 404, and the read never mints a slot
- `GET /api/voices` → `{voices, system: "client"}` — every engine in `.data/endpoints.json` probed for its voice list, plus the client/system sentinel that answers even with no endpoints file
- `POST /api/direct/probe` with `{"provider": id, "key"?}` → try-before-save: checks the provider's `/models` with the typed key or the stored one, **saves nothing** (not memory, not disk). `200 {"ok": true, "models": n}`; failures keep their meaning — `401 {"ok": false, "error": …}` for a bad key (the provider's own words), `502` unreachable, `504` timeout, `404` unknown provider. Keys are never echoed back.
- `POST /v1/audio/speech` with `{"input", "voice"?, "engine"}` → proxied to the speech server named for `engine` (`kokoro` / `voicebox`) in `.data/endpoints.json`; the audio bytes come back under the server's own content-type, and the server's own errors pass through with status intact (body capped at 64 KiB). With no `endpoints.json` — or no entry for that engine — the answer is always JSON, never an HTML error page: `503 {"error": "no speech server configured for engine '<name>' — set one in .data/endpoints.json"}`
- `POST /api/memory/extract` → one stateless structured-extraction call for the native Swift app. Accepts `{user, assistant}` and returns `{memories: [...]}`; it never writes the memory database. Hermes uses an isolated session id. Claude Code returns 503 rather than borrowing its single visible conversation; explicit memories still work there.
- `POST /api/memory/phrase` → stateless phrasing of one already-selected follow-up. Accepts `{question, summary, character, persona}` and returns `{text}` using the selected character's effective prompt. Selection and scheduling remain native and deterministic; failure falls back to the canonical question.
- `POST /v1/chat/completions` → proxied to Hermes, OpenAI-compatible, SSE streaming

**Config panel element ids** — every input has a stable `id` and a matching
`name`; the `name` equals the `hermes-cfg` key it writes to:

`cfg-name`, `cfg-endpoint`, `cfg-key`, `cfg-model-select`, `cfg-model`,
`cfg-context`, `cfg-system`, `cfg-maxtokens`, `cfg-activity`, `cfg-timestamps`

Buttons: `settings-btn`, `test-settings`, `save-settings`, `reset-settings`,
`close-settings`, `clear-btn`, `send-btn`.

Result of a TEST lands in `#settings-status` (`role="status"`), with class
`ok` or `err`. Link state is on `#status-text` (`LINKED` / `NO LINK` / `ERROR`)
and mirrored to `document.body.dataset.link`.

**localStorage keys**: `hermes-cfg` (the config object), `hermes-session-id`,
`hermes-firstrun`.

When setting the model programmatically, write to `#cfg-model` — the text field
wins over the dropdown.

---

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `NO LINK — Failed to fetch — NO PROXY, RUN: python3 serve.py` | The page is open from disk or the proxy died. Start `serve.py` and use its URL |
| `HTTP 401 — CHECK API KEY: Invalid gateway API key` | Wrong or missing key. Set `API_SERVER_KEY` in `~/.hermes/.env`, or paste it into the API KEY field |
| `HTTP 404: File not found` on TEST | Endpoint path is wrong. It should end in `/v1` |
| `Failed to fetch — UNREACHABLE OR CORS BLOCKED` | Endpoint points at a host that's down, or directly at Hermes without CORS. Use `/v1` and let the proxy handle it |
| `Proxy failed reaching …: Connection refused` | `serve.py` is up but Hermes isn't. Start the Hermes API server, or fix `HERMES_API_URL` |
| Header shows the wrong name | It follows the character on screen. Pick another under the menu bar icon ▸ **Appearance ▸ Character**, or type a DISPLAY NAME to override it |
| LVL meter looks wrong | The provider didn't report a window (`source: default` from `/api/context-length`). Type the real number into CONTEXT WINDOW — it is remembered for that model |

---

## Layout

```
index.html          markup — chat shell + CONFIGURATION panel
app.js              config, streaming, markdown, portrait expression engine
style.css           the entire PS1 look
serve.py            static server + authenticated /v1 proxy + /api/* discovery
test_serve.py       self-check for serve.py's config discovery
test_idle_strip.py  self-check that the three copies of the idle timeline agree
tools_build_idle.py builds a 4-cell eye-swap idle from the raw character sheet
tools_build_video_idle.py  builds a whole-frame idle from a green-screen clip
portrait.png, body_sprites/   sprite assets
```

### Idle animation

While the agent is waiting for input the full-body sprite animates. It is driven
entirely by CSS — `#body-sprite.body-neutral` steps across
`body_sprites/idle_strip.png`, one 296×444 cell per frame, and which cells and
how fast comes from the character's `idle` block in `characters.json`.

There are two kinds of strip.

**Whole frames.** The built-in character's is 40 cells cut from a generated
video clip: she stands, brings her hands together, and lowers them again. The
whole body moves, because every cell is a separate render. The gesture runs at
6fps — the rate the cells were sampled at — and takes 6.7s of a 180s cycle;
cell 0 holds for the rest, so it happens about once every three minutes rather
than never stopping. Rebuild it from a directory of frames:

```bash
python3 tools_build_video_idle.py ~/Desktop/mia_animation_frames body_sprites \
    --seconds 180 --fps 6
```

The clip has to be on a **green** backdrop — the keyer's test is that green is
the brightest channel, which is true of the backdrop and of nothing this
character wears. A white backdrop cannot be keyed at all: her uniform is white,
and every threshold that removes the background also removes her coat. The tool
picks the sub-range whose ends meet (a video model is not asked to loop, and
does not), drops frames to fit the cell count, and prints the `characters.json`
and `style.css` blocks to paste. `pip` and `mubaba` still use the older kind:

**One body, eyes swapped.** A 4-cell strip — open, shut, glance-left,
glance-right — where every cell shares one identical body and only the eye
rectangle differs, so nothing but the eyes can move. It is what a character with
no `idle` block gets, and it is right when the source sheet redraws the whole
character per frame: playing *those* frames as-is makes the body shimmer.

```bash
python3 tools_build_idle.py body_sprites/_source_sheet.png     # the built-in art
python3 tools_build_char.py shut.png gaze.png mubaba --idle --eye 400,890,660,995
```

Timing lives in a `@keyframes` block in `style.css` — the percentages are frame
hold points, and `step-end` makes the frames cut rather than slide. The
animation is disabled under `prefers-reduced-motion`.

The same timeline is written out three times: the `@keyframes`, the `idle` block
in `characters.json`, and the strip's own width. Nothing at runtime notices when
they drift — the web view and the widget simply animate differently — so
`python3 test_idle_strip.py` checks all three agree.

**If you add frames, keep the offsets as exact pixels** (`-256px`, `-512px`, …),
never percentages. The strip is downscaled to fit the sprite box, so with
`image-rendering: pixelated` the offset decides which source pixel each screen
pixel samples. `33.333%` resolves to `-255.9974px`, and that 0.0026px error
re-rounds hundreds of body pixels — the whole character visibly shudders on that
frame, at some browser zoom levels and not others. Exact multiples of the 256px
cell width sample identically at any zoom.

Sanity-check the config discovery (no test framework needed):

```bash
python3 test_serve.py
```

`body_sprites/_source_sheet.png` is the master art for the built-in character —
the eight reaction sprites and the portrait are all derived from it, and so was
the idle strip until the clip replaced it. The other intermediate sheets and
tile dumps were deleted — they were byproducts of building it once, and git
remembers them. The clip itself is not in the repo; `idle_strip.png` is.

---

## Native memory and follow-ups (Swift app)

The macOS app owns an independent SQLite store at
`~/Library/Application Support/Hermes/Memory/vera_memory.db`. It is not browser
localStorage, a Hermes profile memory, or a file inside the replaceable app
bundle. **Agent ▸ Memory…** inspects, edits, approves, resolves, snoozes,
deletes, and exports it as JSON. `/remember <text>` saves an explicit memory
without a model call.

Completed exchanges on the direct and Hermes backends can also produce structured
memory candidates through the bundled proxy. This makes one extra model call per
reply and has an on/off checkbox in the Memory window; disabling it leaves
explicit/manual memories and existing follow-ups working. Low-confidence or
sensitive items stay **pending** and cannot speak until approved. Claude Code
currently supports explicit memories and the Memory window, but not automatic
background extraction.

Follow-up eligibility is deterministic, not semantic-retrieval chance:

- An explicitly dated follow-up becomes eligible on its due date.
- An undated open loop waits two days.
- Asking writes a three-day cooldown before the message is delivered.
- Resolved items stay silent until reopened; snoozed items wait out their snooze.
- Each launch or `/new` selects at most one eligible item. If none is due, Vera
  does not force a memory into the greeting.
- The selected opening is phrased through the active model using the selected
  character's effective persona prompt. The canonical follow-up stays unchanged
  in SQLite and is used verbatim if phrasing fails.

`Widget/Sources/Memory.swift` owns storage, state transitions, and ranking;
`MemoryEngine.swift` validates extraction; `MemoryWindow.swift` is the native UI.
`memory_extractor.py` only builds and validates the stateless model response.
`tests/memory/main.swift` and `test_memory_extractor.py` exercise both sides.

---

## macOS widget

This repo also builds a desktop-pet version of the skin — the sprite lives on
your desktop and the chat opens beside her. See **[WIDGET.md](WIDGET.md)**.

```bash
./build.sh run
```

The widget loads this same `index.html` with `?widget=1` rather than forking it,
so changes to the chat UI land in both. Two things exist only for it:
`body.widget` in `style.css`, and the `/api/push` channel in `serve.py` that
lets the agent speak first.
