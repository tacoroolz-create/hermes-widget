# Hermes Skin

A PS1/Final-Fantasy-styled chat front-end for a Hermes Agent API server. Static
HTML/CSS/JS plus a small Python proxy — no build step, no npm, no dependencies
beyond the Python standard library.

---

## Quick start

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
Hermes Skin → http://127.0.0.1:8766/
```

### Why the proxy?

Opening `index.html` directly from disk will *not* work. The browser would have
to talk to the Hermes API cross-origin, which it blocks (no CORS headers), and
you'd have to paste your API key into the browser. `serve.py` serves the page
and proxies `/v1/*` to Hermes on the same origin, injecting the key server-side.

---

## Configuration

Everything is set through the **CFG** button in the header. Settings are stored
in browser `localStorage` under `hermes-cfg` — they are per-browser, not shared,
and never written back to disk.

| Field | Meaning | Leave blank / default |
|---|---|---|
| **DISPLAY NAME** | Overrides the name on the portrait, header and replies | Blank → the profile name detected by `serve.py`, else `HERMES` |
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

## Environment variables

Read by `serve.py` at startup:

| Variable | Default | Purpose |
|---|---|---|
| `HERMES_API_URL` | `http://127.0.0.1:8642` | Upstream Hermes API |
| `API_SERVER_KEY` | read from `$HERMES_HOME/.env` | Key the proxy injects |
| `HERMES_HOME` | `~/.hermes` | Where `.env` and `config.yaml` live |
| `HERMES_SKIN_HOST` | `127.0.0.1` | Bind address |
| `HERMES_SKIN_PORT` | `8766` | Bind port |
| `HERMES_PROFILE` | auto-detected | Profile name shown in the UI |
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
- `GET /api/context-length?model=<id>` → `{model, contextLength, source}` — `source` is `provider`, `claude`, `cache`, or `default`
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
| Header shows `HERMES` instead of the profile | No profile detected. Set `HERMES_PROFILE`, or type a DISPLAY NAME |
| LVL meter looks wrong | The provider didn't report a window (`source: default` from `/api/context-length`). Type the real number into CONTEXT WINDOW — it is remembered for that model |

---

## Layout

```
index.html          markup — chat shell + CONFIGURATION panel
app.js              config, streaming, markdown, portrait expression engine
style.css           the entire PS1 look
serve.py            static server + authenticated /v1 proxy + /api/* discovery
test_serve.py       self-check for serve.py's config discovery
tools_build_idle.py rebuilds the idle animation from the raw character sheet
portrait.png, body_sprites/   sprite assets
```

### Idle animation

While the agent is waiting for input the full-body sprite blinks and glances
around. It is driven entirely by CSS — `#body-sprite.body-neutral` plays
`hermesIdle` over `body_sprites/idle_strip.png`, a 4-cell strip:

| cell | pose | used for |
|---|---|---|
| 0 | eyes open | the resting pose, ~60% of the loop |
| 1 | eyes shut | three blinks per 8s cycle |
| 2 | glance left | one look-away |
| 3 | glance right | the return |

Every cell shares **one identical body** — only the eye rectangle differs. That
matters: the raw sheet redraws the whole character on each frame, so playing the
frames as-is makes the body shimmer. `tools_build_idle.py` composites instead,
and the two glance cells are synthesised by sliding the base frame's own iris.

To rebuild after editing the sheet:

```bash
python3 tools_build_idle.py body_sprites/_source_sheet.png
```

Timing lives in the `@keyframes hermesIdle` block in `style.css` — the
percentages are frame hold points, and `step-end` makes the eyes cut rather than
slide. The animation is disabled under `prefers-reduced-motion`.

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

`body_sprites/_source_sheet.png` is the master art for the built-in character
and the only input `tools_build_idle.py` takes; everything shipped is derived
from it. The other intermediate sheets and tile dumps were deleted — they were
byproducts of building it once, and git remembers them.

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
