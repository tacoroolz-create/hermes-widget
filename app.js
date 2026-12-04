const DEFAULTS = {
  name:       '',     // blank = use profile name from proxy
  endpoint:   '/v1',
  key:        '',
  model:      'hermes-agent',
  system:     '',
  maxTokens:  0,
  contextLength: 131072,
  activity:   true,
  timestamps: false,
  provider:   '',        // direct backend: this browser's last provider pick (the server is the truth)
  voiceEngine: 'system',
  voiceId:    '',
};

let activeProfile = 'default';       // detected from serve.py
let availableModels = [];             // detected from serve.py
let activeBackend = 'hermes';         // detected from serve.py; hermes is the default
let providersCatalog = [];            // /api/providers catalog half: label, base, needsKey, keyURL
let providerState = [];               // /api/providers state half: hasKey, model, active
// Clicking a card only previews — pendingProvider commits to the server on
// SAVE, so Esc can always mean "nothing changed".
let pendingProvider = '';
// #cfg-endpoint as the panel found it, snapshotted before the active card's
// auto-select mirrors a base over it: how selectProvider tells a custom
// endpoint saved in a previous session (leave it alone) apart from anything
// typed this session (the card's base wins).
let endpointOnOpen = '';

// Single source of truth for the agent's shown name — cfg override, else the
// character on screen, else the profile detected by serve.py, else the
// fallback. The character is who you are talking to; the profile is which
// backend home answers, which is a different question and was never a name
// anyone wanted on screen. 'default' is the profile *fallback*, so it is
// skipped for the same reason.
const displayName = () =>
  cfg.name
  || characterManifest?.characters?.[activeCharacter]?.label
  || (activeProfile === 'default' ? '' : activeProfile)
  || 'MIA';

// /v1/models reports the agent ids the API serves; /api/skin-config also digs
// the LLM ids out of config.yaml. Union them — neither list is a superset.
function mergeModels(list) {
  if (list?.length) availableModels = [...new Set([...availableModels, ...list])].sort();
}

const TOOL_LABELS = {
  web_search:    'SCANNING WEB',
  search:        'SCANNING WEB',
  browse:        'BROWSING',
  extract:       'EXTRACTING',
  image_gen:     'GENERATING IMAGE',
  image:         'GENERATING IMAGE',
  tts:           'SYNTHESIZING AUDIO',
  code:          'EXECUTING CODE',
  read_file:     'READING FILE',
  write_file:    'WRITING FILE',
  terminal:      'RUNNING COMMAND',
  default:       'PROCESSING',
};

// ── Widget mode ───────────────────────────────────────────────────────────────
// The macOS widget loads this same page with ?widget=1 and hosts the sprite as
// a native window instead of a DOM element. One codebase, two shells: the only
// differences are which chrome is visible (style.css `body.widget`) and where
// expressions go — over the WKWebView bridge instead of a CSS class swap.
const WIDGET = new URLSearchParams(location.search).has('widget');
const spriteBridge = window.webkit?.messageHandlers?.sprite ?? null;

// "Open in Browser" hands the browser the same ?widget=1 URL the chat window
// loads, so the browser tab hides the portrait too. `spriteBridge` is what tells
// the two apart — it exists only inside the widget's own WebView — and a browser
// tab is the one with room to offer the portrait back. The body sprite stays off
// in both: the sprite is already on the desktop.
const PORTRAIT_TOGGLE = WIDGET && !spriteBridge;

function toSprite(payload) {
  try { spriteBridge?.postMessage(payload); } catch { /* not hosted — ignore */ }
}

let cfg = loadConfig();
let history = [];
let streaming = false;
// The in-flight completion, so clearing or switching backends can cancel it
// rather than being refused until it finishes.
let inflight = null;
let sessionId = localStorage.getItem('hermes-session-id') || '';
let lastTokens = { prompt: 0, completion: 0, total: 0 };
// When the streaming reply was last re-rendered — see the paint budget in send().
let lastPaint = 0;

// ── Portrait expression system ────────────────────────────────────────────────

// Sprite sheet layout (4 cols × 2 rows):
// neutral | happy | sad | surprised
// annoyed | thinking | excited | flustered

const EMOTION_TO_SPRITE = {
  neutral:   'expr-neutral',
  happy:     'expr-happy',
  excited:   'expr-excited',
  sad:       'expr-sad',
  surprised: 'expr-surprised',
  thinking:  'expr-thinking',
  blush:     'expr-flustered',
  annoyed:   'expr-annoyed',
};

const EMOTION_TO_BODY = {
  neutral:   'body-neutral',
  happy:     'body-happy',
  excited:   'body-excited',
  sad:       'body-sad',
  surprised: 'body-surprised',
  thinking:  'body-thinking',
  blush:     'body-flustered',
  annoyed:   'body-annoyed',
};

const ALL_EXPR_CLASSES = Object.values(EMOTION_TO_SPRITE);
const ALL_BODY_CLASSES = Object.values(EMOTION_TO_BODY);

// ── Character selection ───────────────────────────────────────────────────────
//
// The sprites live behind CSS custom properties (see style.css), so swapping
// characters is nine setProperty calls and no DOM work. The variable must carry
// the whole url(...) value: CSS cannot splice a directory variable into a path.
//
// The class suffix and the filename disagree for one state — CSS says
// `body-annoyed`, the file on disk is `angry.png` — so the mapping is explicit
// rather than inferred from the class name.
const BODY_SPRITE_FILES = {
  happy: 'happy', sad: 'sad', surprised: 'surprised', annoyed: 'angry',
  thinking: 'thinking', excited: 'excited', flustered: 'flustered',
};

/// Expression name → artwork name, for looking up a `react` range. The same two
/// mismatches the sprite files have: `blush` is drawn by flustered, `annoyed` by
/// angry.
const REACT_ARTWORK = { ...BODY_SPRITE_FILES, blush: 'flustered' };

let characterManifest = null;
let activeCharacter = '';

function applyCharacter(name) {
  const c = characterManifest?.characters?.[name];
  if (!c) return false;
  const root = document.documentElement.style;
  for (const [slot, file] of Object.entries(BODY_SPRITE_FILES)) {
    root.setProperty(`--sprite-${slot}`, `url('${c.dir}/${file}.png')`);
  }
  root.setProperty('--sprite-idle', `url('${c.dir}/idle_strip.png')`);
  // A rendered character shows a mood with her body, so style.css drops the
  // per-expression colour filters for her: tinting flat artwork reads as her
  // skin/plastic changing colour rather than as light on it. `react` means a
  // PS1 reaction strip, not "has body artwork" — Vera/Mia/Pip/Mubaba have no
  // react strip but are still rendered characters. The legacy body_sprites
  // robot is the one that needs the tint.
  const rendered = !!c.react || (!!c.dir && c.dir !== 'body_sprites');
  document.body.classList.toggle('rendered-character', rendered);
  root.setProperty('--sprite-portrait', `url('${c.portrait}')`);
  // Same clear-then-set as the glow below: a wider strip left set behind would
  // slice the next character's 4 cells into eighths.
  for (const k of ['cells', 'cols', 'rows', 'anim', 'seconds']) root.removeProperty(`--idle-${k}`);
  if (c.idle) {
    root.setProperty('--idle-cells', c.idle.cells);
    root.setProperty('--idle-anim', c.idle.anim);
    if (c.idle.seconds) root.setProperty('--idle-seconds', `${c.idle.seconds}s`);
    // A strip too wide to be one texture wraps into rows; the cell count alone
    // no longer says how to slice it.
    if (c.idle.cols) {
      root.setProperty('--idle-cols', c.idle.cols);
      root.setProperty('--idle-rows', Math.ceil(c.idle.cells / c.idle.cols));
    }
  }
  // Clearing first matters: switching from a glowing character to a plain one
  // would otherwise leave the previous lens burning over the new sprite.
  for (const k of ['x', 'y', 'size', 'color']) root.removeProperty(`--glow-${k}`);
  if (c.glow) {
    root.setProperty('--glow-x', `${c.glow.x}px`);
    root.setProperty('--glow-y', `${c.glow.y}px`);
    root.setProperty('--glow-size', `${c.glow.size}px`);
    root.setProperty('--glow-color', c.glow.color);
  }
  activeCharacter = name;
  syncNameChrome();   // the shown name is the character's, so it moves with her
  return true;
}

// Explicit choice beats a binding beats the default. Without the first rule a
// user who picked a character would silently lose it every time the backend
// changed, since /backend re-runs this.
function resolveCharacter() {
  const pinned = localStorage.getItem('hermes-character');
  if (pinned && characterManifest?.characters?.[pinned]) return pinned;
  const bind = characterManifest?.bind || {};
  return bind[`backend:${activeBackend}`]
      || bind[`profile:${activeProfile}`]
      || characterManifest?.default
      || 'mia';
}

// Picking a character is picking everything she is bound to, not just her
// artwork: the agent that answers as her and the model it answers with. Kept
// out of applyCharacter deliberately — cmdBackend calls that one, so a backend
// switch inside it would be a loop.
async function switchCharacter(name) {
  if (!applyCharacter(name)) return false;
  localStorage.setItem('hermes-character', name);
  const c = characterManifest.characters[name];
  if (c.backend && c.backend !== activeBackend) await cmdBackend(c.backend);
  // After the backend switch and not before: cmdBackend restores whichever
  // model that backend last used, which would otherwise overwrite hers.
  if (c.model && c.model !== cfg.model) {
    const previous = cfg.model;
    cfg.model = c.model;
    await applyModelContext(cfg.model);
    appendSystemMsg(`◆ Model: ${previous} → ${cfg.model}`);
  }
  return true;
}

async function loadCharacters() {
  try {
    const res = await fetch('characters.json', { cache: 'no-store' });
    if (!res.ok) return;                 // no manifest: CSS fallbacks still work
    characterManifest = await res.json();
    applyCharacter(resolveCharacter());
  } catch {
    /* Same as above — a missing or malformed manifest leaves the built-in
       character rendering from the CSS fallback values, so the widget still
       runs. Not worth a visible error. */
  }
}

let currentExpression = '';
let reactTimeout = null;
let reactStep = null;

/// Show or put away the portrait, and remember which. localStorage rather than
/// the proxy's settings: this is one viewer's preference for one browser, and
/// the widget's own chat window never asks.
function setPortraitOpen(open) {
  document.body.classList.toggle('portrait-open', open);
  const btn = document.getElementById('portrait-toggle');
  if (btn) btn.setAttribute('aria-expanded', String(open));
  const frame = document.getElementById('portrait-frame');
  if (frame) frame.title = open ? 'Hide portrait' : '';
  try { localStorage.setItem('portraitOpen', open ? '1' : '0'); } catch { /* private mode */ }
}

/// How much faster she leaves a pose than she takes one up — see EXIT_RATE in
/// Sprite.swift, which does the same thing for the desktop sprite.
const EXIT_RATE = 1.6;

/// Play the body sprite out of one pose and into another, for a character whose
/// manifest declares a `react` strip — otherwise the class swap's single still
/// is what there is, which is every hand-drawn character.
///
/// Every move in the strip is rendered *from neutral*, so playing one straight
/// while she is already in a pose teleports her limbs on the first frame.
/// Rendering every pair instead is 56 transitions and a quarter of a gigabyte,
/// so she leaves the pose she is in the way she entered it: the old range
/// backwards, then the new one forwards, as one sequence.
///
/// A timer rather than more generated `@keyframes`: the idle runs forever and
/// belongs on the compositor, but a move is over in well under a second, and one
/// range per expression per character is a lot of CSS to keep in step with the
/// manifest for something a setTimeout does in a few lines. Clearing the inline
/// styles is what hands the element back to its class, which is how the end of
/// an exit becomes the idle again.
function playBodyReaction(body, mapped, previous) {
  if (reactStep) { clearTimeout(reactStep); reactStep = null; }
  const clear = () => {
    for (const k of ['background-image', 'background-size', 'background-position']) {
      body.style.removeProperty(k);
    }
  };
  const c = characterManifest?.characters?.[activeCharacter];
  const react = c?.react;
  if (!react || matchMedia('(prefers-reduced-motion: reduce)').matches) return clear();

  const into = react.states[REACT_ARTWORK[mapped]];
  const out = previous === mapped ? null : react.states[REACT_ARTWORK[previous]];
  if (!into && !out) return clear();

  const cols = react.cols || react.cells;
  const rows = Math.ceil(react.cells / cols);
  const ms = 1000 / (react.fps || 12);
  // (cell, ms) — leaving quicker than arriving, the same split Sprite.swift makes.
  const steps = [];
  if (out) for (let i = out[1]; i >= out[0]; i--) steps.push([i, ms / EXIT_RATE]);
  if (into) for (let i = into[0]; i <= into[1]; i++) steps.push([i, ms]);

  body.style.backgroundImage = `url('${c.dir}/react_strip.png')`;
  body.style.backgroundSize = `${cols * 100}% ${rows * 100}%`;
  // Exact pixel offsets, never percentages — style.css's note above the idle
  // keyframes is why: a fractional offset re-rounds hundreds of body pixels
  // under image-rendering:pixelated and she shudders on that frame.
  let n = 0;
  const tick = () => {
    const [cell, hold] = steps[n++];
    body.style.backgroundPosition =
      `${-(cell % cols) * 256}px ${-Math.floor(cell / cols) * 384}px`;
    if (n >= steps.length) {
      // An exit ends one frame short of neutral; dropping the inline styles
      // there hands her back to `.body-neutral` and the idle picks up. After
      // `hold`, not immediately — clearing in the same tick that set the last
      // cell means the last cell is never actually on screen, and Sprite.swift
      // schedules its hand-over off the full duration.
      reactStep = into ? null : setTimeout(() => { reactStep = null; clear(); }, hold);
      return;
    }
    reactStep = setTimeout(tick, hold);
  };
  tick();
}

function setPortraitExpression(expr, toNative = true) {
  // Map unknown expressions to neutral
  const mapped = EMOTION_TO_SPRITE[expr] ? expr : 'neutral';

  // Track whether the expression actually changed
  const prevExpression = currentExpression;
  currentExpression = mapped;

  // The native sprite is the widget's body sprite — it only needs the changes,
  // since Core Animation plays each one-shot once per expression, same as CSS.
  // `toNative` is false for the post-reply neutral reset: in voice mode the
  // native sprite is driven by the speech timeline (dominant at start, neutral
  // at end), not by the text stream, so a delayed reset here would blank her
  // face mid-sentence.
  if (mapped !== prevExpression && toNative) toSprite({ expr: mapped });

  // Portrait frame. Guard this block rather than returning from the whole
  // function: the widget's chat window has no portrait, and an early return
  // here would strand the body sprite on neutral forever.
  const el = document.getElementById('portrait-sprite');
  if (el) {
    // Always re-apply portrait expression + react bounce
    el.classList.remove(...ALL_EXPR_CLASSES);
    el.classList.add(EMOTION_TO_SPRITE[mapped] || 'expr-neutral');

    // Bounce/reaction animation on every trigger
    if (reactTimeout) clearTimeout(reactTimeout);
    el.classList.remove('reacting');
    // force reflow so animation restarts
    void el.offsetWidth;
    el.classList.add('reacting');
    reactTimeout = setTimeout(() => el.classList.remove('reacting'), 320);
  }

  // Update full-body sprite — only swap class when expression changes
  // (one-shot animations play once per expression change, not every chunk)
  const body = document.getElementById('body-sprite');
  if (body && mapped !== prevExpression) {
    body.classList.remove(...ALL_BODY_CLASSES);
    void body.offsetWidth;  // force reflow so one-shot animation restarts
    body.classList.add(EMOTION_TO_BODY[mapped] || 'body-neutral');
    playBodyReaction(body, mapped, prevExpression);
  }
}

// Emoji → expression mapping.  Checked on every streaming chunk so the
// portrait reacts in real-time as emojis appear in the stream.
const EMOJI_MAP = [
  // Happy / smile — various smiley faces
  { expr: 'happy',     re: /[\u{1F600}\u{1F603}\u{1F604}\u{1F60A}\u{1F60C}\u{1F60F}\u{1F61C}\u{1F61D}\u{1F92A}\u{1F970}\u{1F929}\u{1F601}\u{1F605}\u{1F913}\u{1F642}\u{1F917}\u{1F970}\u{263A}\u{2639}]/u },
  // Sad / crying
  { expr: 'sad',       re: /[\u{1F622}\u{1F62D}\u{1F641}\u{1F613}\u{1F61E}\u{1F625}\u{1F62A}\u{1F62B}\u{1F972}\u{1F97A}\u{1F979}\u{2639}\u{1FAE4}\u{1FAE3}]/u },
  // Surprised / shocked
  { expr: 'surprised', re: /[\u{1F62E}\u{1F632}\u{1F628}\u{1F630}\u{1F631}\u{1F62F}\u{1F626}\u{1F627}\u{1F92E}\u{1F928}\u{1F92F}\u{1F635}\u{1F633}\u{1FAE5}]/u },
  // Excited — big grins, stars, party, sparkles, music
  { expr: 'excited',   re: /[\u{1F602}\u{1F606}\u{1F609}\u{1F923}\u{1F929}\u{1F973}\u{1F92D}\u{1F971}\u{2728}\u{1F389}\u{1F31F}\u{1F4AB}\u{1F9E0}\u{1F60B}\u{1F60E}\u{1F917}\u{1F970}\u{1F9D0}\u{2606}\u{2605}\u{266A}\u{266B}\u{266C}\u{1F3B5}\u{1F3B6}\u{1F50D}\u{2705}\u{2728}\u{1F525}\u{1F4AA}\u{1F44A}\u{1F389}\u{1F38A}]/u },
  // Blush / flustered — hearts, shy, love
  { expr: 'blush',     re: /[\u{1F60A}\u{1F633}\u{1F97A}\u{1F970}\u{1F495}\u{1F496}\u{1F497}\u{1F498}\u{1F499}\u{1F49C}\u{1F49D}\u{1F49E}\u{1F49F}\u{1F493}\u{1F494}\u{1F5A4}\u{1F90D}\u{1F90E}\u{1F9D1}\u{200D}\u{2764}\u{FE0F}\u{2763}\u{FE0F}\u{2661}\u{2665}\u{1F495}]/u },
  // Annoyed / angry
  { expr: 'annoyed',   re: /[\u{1F620}\u{1F621}\u{1F92C}\u{1F612}\u{1F611}\u{1F614}\u{1F644}\u{1F624}\u{1F629}\u{1F62C}\u{1F637}\u{1F928}\u{1F925}\u{1F92B}\u{1F924}\u{1F976}\u{1F620}\u{1FAE2}]/u },
  // Thinking
  { expr: 'thinking',  re: /[\u{1F914}\u{1F9D0}\u{1F4AD}\u{1F9E0}\u{1F9E1}]/u },
];

// Kaomoji (Japanese text emoticons) — very common in Hermes Agent output.
// These are checked AFTER unicode emojis but BEFORE text patterns.
// Uses simple string matching (indexOf) for reliability.
const KAOMOJI_MAP = [
  // Happy / content — (◕‿◕), (˙ω˙), (´｡• ᵕ •｡`), (つ´ω`)つ, ~￣▽￣)~, ^w^, (·ω·), ʕ•ᴥ•ʔ, \(^O^)/, *^(>v<*)v, ♪~(>∇・)
  { expr: 'happy',     re: /\(◕‿◕\)|\(˙ω˙\)|\(´｡• ᵕ •｡`|つ´ω`\)つ|~￣▽￣\)|\^w\^|\(·ω·\)|٩\(◕‿◕\)|✧*。|ʕ•ᴥ•ʔ|\\?\(\^O?\^\)\/?|\*\^\(>v<\*\)v|♪~\(>∇・\)/ },
  // Sad / apologetic — (´•̥̥̥ω•̥̥̥`), (｡•́︿•̀｡), (´- -`), T_T, ;_;
  { expr: 'sad',       re: /\(´•̥̥̥ω•̥̥̥`|\(｡•́︿•̀｡|T_T|;_;|\(´- -`/ },
  // Excited / celebratory — ヽ(>∀<☆)ノ, ヽ(!∃!)ノ, ★, ☆, ♪, ✧, ✅, 🔥, 💪
  { expr: 'excited',   re: /ヽ\(>∀<★?\)ノ|ヽ\(!∃!\)ノ|★|☆|♪|✧|✅|🔥|💪/ },
  // Blush / flustered / love — (｡♥‿♥｡), (·ω·), ♥, ♡
  { expr: 'blush',     re: /\(｡♥‿♥｡|\(·ω·\)|♥|♡/ },
  // Surprised — (°O°), (°◯°), ⊙_⊙, (!∃!)
  { expr: 'surprised', re: /\(°[O◯]°\)|⊙_⊙|\(!∃!\)/ },
  // Thinking — (··), (ﾟ·ᴗ·ﾟ)
  { expr: 'thinking',  re: /\(\.\.\)|ﾟ·ᴗ·ﾟ/ },
  // Annoyed / frustrated — (¬_¬), (´ㅂ`)
  { expr: 'annoyed',   re: /\(¬_¬\)|\(´ㅂ`/ },
];

// Text-based fallback patterns (lower priority than emojis)
const TEXT_PATTERNS = [
  { expr: 'surprised', re: /oh no|uh oh|oops|yikes|watch out/i },
  { expr: 'blush',     re: /aww+|how (sweet|cute|lovely)|that'?s (sweet|kind)|you'?re (sweet|kind)/i },
  { expr: 'excited',   re: /(amazing|incredible|fantastic|excellent|wonderful|perfect|brilliant|awesome|great job|nailed it|done|complete|success|voila)[!.]?/i },
  { expr: 'excited',   re: /!!/ },
  { expr: 'happy',     re: /!/ },
  { expr: 'thinking',  re: /hmm+|let me (think|consider|check)|interesting\.\.\.|perhaps|well,|looking at|let'?s see/i },
  { expr: 'sad',       re: /unfortunately|i('m| am) (sorry|afraid)|cannot|unable|can'?t|error|fail|oh no|whoops/i },
];

function detectExpression(text) {
  // Scan the most recent 200 chars for emoji triggers.
  // Emojis take priority over kaomoji, which take priority over text patterns.
  const recent = text.slice(-200);

  // 1) Check for unicode emojis in the recent text
  for (const e of EMOJI_MAP) {
    if (e.re.test(recent)) return e.expr;
  }

  // 2) Check for kaomoji (text emoticons like (◕‿◕), (´•̥̥̥ω•̥̥̥`), etc.)
  for (const k of KAOMOJI_MAP) {
    if (k.re.test(recent)) return k.expr;
  }

  // 3) Fall back to text patterns
  for (const p of TEXT_PATTERNS) {
    if (p.re.test(recent)) return p.expr;
  }

  return 'neutral';
}

// The reply's single mood for voice mode: one face and one sound at the start
// of speech, instead of a face per emoji as the text streams in. The mood is
// whichever expression turns up most often across the whole reply — emoji,
// kaomoji and text patterns all count, and ties break toward the earlier tier
// (emoji > kaomoji > text), which is the order they are tallied in.
function dominantExpression(text) {
  const tally = {};
  const order = [];
  const bump = (expr, n) => {
    if (!n) return;
    if (!(expr in tally)) { tally[expr] = 0; order.push(expr); }
    tally[expr] += n;
  };
  for (const e of EMOJI_MAP) bump(e.expr, countMatches(e.re, text));
  for (const k of KAOMOJI_MAP) bump(k.expr, countMatches(k.re, text));
  for (const p of TEXT_PATTERNS) bump(p.expr, countMatches(p.re, text));
  let best = 'neutral';
  let bestN = 0;
  for (const expr of order) {
    if (tally[expr] > bestN) { best = expr; bestN = tally[expr]; }
  }
  return best;
}

// Count every occurrence of a regex in text. The maps' regexes are written
// without the global flag (they are used for a single `.test` elsewhere), so a
// global copy is built here to count all matches rather than just the first.
function countMatches(re, text) {
  const flags = re.flags.includes('g') ? re.flags : re.flags + 'g';
  const m = text.match(new RegExp(re.source, flags));
  return m ? m.length : 0;
}

// ── Config ────────────────────────────────────────────────────────────────────

function loadConfig() {
  try {
    const saved = JSON.parse(localStorage.getItem('hermes-cfg') || '{}');
    const merged = { ...DEFAULTS, ...saved };
    // Migrate old direct-API default to proxy path
    if (merged.endpoint === 'http://127.0.0.1:8642/v1') {
      merged.endpoint = DEFAULTS.endpoint;
    }
    return merged;
  } catch {
    return { ...DEFAULTS };
  }
}

function saveConfig() {
  localStorage.setItem('hermes-cfg', JSON.stringify(cfg));
}

// Context window is a property of the model, not of the widget. Learned once
// per model — from the server if the provider will say, otherwise from the
// number typed in CONFIGURATION — and remembered, so switching models back and
// forth never asks again.
function ctxByModel() {
  try { return JSON.parse(localStorage.getItem('hermes-ctx-by-model') || '{}'); }
  catch { return {}; }
}

// tokens = 0 forgets the model, which is the only way back to auto-detection
// once a hand-entered number has been remembered for it.
function rememberContext(model, tokens) {
  if (!model) return;
  try {
    const all = ctxByModel();
    if (tokens) all[model] = tokens; else delete all[model];
    localStorage.setItem('hermes-ctx-by-model', JSON.stringify(all));
  } catch { /* storage unavailable — the meter just uses the current value */ }
}

async function contextFor(model) {
  const known = ctxByModel()[model];
  if (known) return known;
  try {
    const res = await fetch(`/api/context-length?model=${encodeURIComponent(model || '')}`,
                            { cache: 'no-store' });
    const d = await res.json();
    if (d.contextLength && d.source !== 'default') rememberContext(model, d.contextLength);
    return d.contextLength || DEFAULTS.contextLength;
  } catch {
    return DEFAULTS.contextLength;   // static file server, no proxy
  }
}

// Every path that changes the model routes through here, so the meter is never
// left measuring against the previous model's window.
async function applyModelContext(model = cfg.model, typed = 0) {
  if (typed) rememberContext(model, typed);
  cfg.contextLength = typed || await contextFor(model);
  saveConfig();
  updateContextUI();
}

// ── Transcript ────────────────────────────────────────────────────────────────
//
// The conversation used to live only in `history`, so a reload, a relaunch or a
// backend switch — which reloads the page — threw it away with no warning. It is
// stored per backend because the two are separate conversations: hermes replays
// this array to the API every turn, and Claude Code keeps its own transcript on
// disk that this only mirrors.
const HISTORY_MAX = 60;   // messages kept; the chat log is not an archive
const historyKey = (backend = activeBackend) => `hermes-history-${backend}`;

function saveHistory(backend = activeBackend) {
  try {
    localStorage.setItem(historyKey(backend), JSON.stringify(history.slice(-HISTORY_MAX)));
    // The LVL meter goes with it. A restored conversation beside a meter reading
    // 00 is a small lie about how full the window is.
    localStorage.setItem(`${historyKey(backend)}-tokens`, JSON.stringify(lastTokens));
  } catch { /* quota or private mode — the session works, it just won't survive */ }
}

function loadHistory(backend = activeBackend) {
  try {
    const saved = JSON.parse(localStorage.getItem(historyKey(backend)) || '[]');
    return Array.isArray(saved) ? saved.filter(m => m?.role && typeof m.content === 'string') : [];
  } catch { return []; }
}

// Replace what is on screen with `history`, or the welcome block if it is empty.
function showTranscript(note = '') {
  $('messages').innerHTML = '';
  if (history.length) {
    for (const m of history) appendMessage(m.role, m.content);
    if (note) appendSystemMsg(note);
    return;
  }
  const welcome = document.createElement('div');
  welcome.id = 'welcome';
  welcome.innerHTML = `
    <p class="welcome-name">${escHtml(displayName())}</p>
    <p class="ready-text">${escHtml(note || 'System ready.')}<br>Awaiting your command<span class="blink">…</span></p>
    <p class="endpoint-hint">ENDPOINT: ${escHtml(cfg.endpoint)}</p>
  `;
  $('messages').appendChild(welcome);
}

function ensureSessionId() {
  if (!sessionId) {
    sessionId = `skin-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
    localStorage.setItem('hermes-session-id', sessionId);
  }
  return sessionId;
}

// ── Markdown (minimal) ────────────────────────────────────────────────────────

// Everything outside a fence is escaped *before* any markup is inserted.
//
// Model output is not trusted input. An agent that reads a web page, a repo or
// an email can be told by that content what to write, and this page renders the
// result with innerHTML into a document that holds the API key in localStorage,
// can POST to /v1/chat/completions on its own origin, and — in the widget —
// owns a bridge into the native host. Unescaped output meant a single
// `<img src=x onerror=…>` in a reply was script execution with all of that in
// reach. Escaping first is why the blockquote pattern matches `&gt;`.
function renderMarkdown(text) {
  const blocks = [];
  text = text.replace(/```([\w]*)\n?([\s\S]*?)```/g, (_, lang, code) => {
    const i = blocks.length;
    blocks.push(`<pre><code>${escHtml(code.trim())}</code></pre>`);
    return `\x00BLOCK${i}\x00`;
  });

  text = escHtml(text);

  text = text.replace(/`([^`]+)`/g, (_, c) => `<code>${c}</code>`);
  text = text.replace(/^### (.+)$/gm, '<h3>$1</h3>');
  text = text.replace(/^## (.+)$/gm,  '<h2>$1</h2>');
  text = text.replace(/^# (.+)$/gm,   '<h1>$1</h1>');
  text = text.replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>');
  text = text.replace(/\*(.+?)\*/g,     '<em>$1</em>');
  text = text.replace(/^---+$/gm, '<hr>');
  text = text.replace(/^&gt; (.+)$/gm, '<blockquote>$1</blockquote>');
  text = text.replace(/\[([^\]]+)\]\(([^)]+)\)/g,
    (_, label, href) => `<a href="${safeUrl(href)}" target="_blank" rel="noopener noreferrer">${label}</a>`);

  text = text.replace(/((?:^[*\-] .+\n?)+)/gm, match => {
    const items = match.trim().split('\n')
      .map(l => `<li>${l.replace(/^[*\-] /, '')}</li>`).join('');
    return `<ul>${items}</ul>`;
  });

  text = text.replace(/((?:^\d+\. .+\n?)+)/gm, match => {
    const items = match.trim().split('\n')
      .map(l => `<li>${l.replace(/^\d+\. /, '')}</li>`).join('');
    return `<ol>${items}</ol>`;
  });

  text = text.split(/\n{2,}/).map(p => {
    p = p.trim();
    if (!p || p.startsWith('<')) return p;
    return `<p>${p.replace(/\n/g, '<br>')}</p>`;
  }).join('\n');

  text = text.replace(/\x00BLOCK(\d+)\x00/g, (_, i) => blocks[i]);
  return text;
}

// Quotes included: the link rule below drops a captured URL into an attribute,
// and without them `[x](" onerror="…)` closes the attribute and opens another.
function escHtml(s) {
  return s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;')
          .replace(/"/g,'&quot;').replace(/'/g,'&#39;');
}

// A link is a click away from running whatever its scheme says. Only schemes
// that navigate survive; javascript:, data: and friends keep their visible label
// but lead nowhere.
function safeUrl(href) {
  const url = href.trim();
  return /^(https?:\/\/|mailto:|#|\.{0,2}\/)/i.test(url) ? url : '#';
}

// ── DOM helpers ───────────────────────────────────────────────────────────────

const $ = id => document.getElementById(id);

function ts() {
  if (!cfg.timestamps) return '';
  const d = new Date();
  const pad = n => String(n).padStart(2, '0');
  return `<span class="msg-ts">[${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}]</span> `;
}

function appendMessage(role, content, isStreaming = false) {
  $('welcome')?.remove();

  const div = document.createElement('div');
  div.className = `msg ${role}`;

  const sigil = role === 'user' ? '▶' : '◆';
  const label = role === 'user' ? 'YOU' : displayName();

  div.innerHTML = `
    <div class="msg-meta">${ts()}<span class="msg-sigil">${sigil}</span> <span>${escHtml(label)}</span></div>
    <div class="msg-body${isStreaming ? ' stream-cursor' : ''}">${renderMarkdown(content)}</div>
  `;

  $('messages').appendChild(div);
  scrollBottom();
  return div.querySelector('.msg-body');
}

function appendError(msg) {
  const div = document.createElement('div');
  div.className = 'msg error';
  div.innerHTML = `
    <div class="msg-meta"><span class="msg-sigil">✕</span> <span>ERROR</span></div>
    <div class="msg-body">${escHtml(msg)}</div>
  `;
  $('messages').appendChild(div);
  scrollBottom();
}

function scrollBottom() {
  const el = $('messages');
  el.scrollTop = el.scrollHeight;
}

function setActivity(label) {
  if (!cfg.activity) return;
  const bar = $('activity-bar');
  if (label) {
    $('activity-text').textContent = label;
    bar.classList.remove('hidden');
    setStatus('BUSY', 'busy');
  } else {
    bar.classList.add('hidden');
  }
}

// The send button turns into STOP rather than going dead. A reply you did not
// want is exactly when you need a control, and the only way to stop one used to
// be /new — which also threw away the conversation to do it.
function setInputDisabled(v) {
  $('input').disabled = v;
  $('send-btn').textContent = v ? 'STOP' : 'OK';
  $('send-btn').classList.toggle('stopping', v);
  streaming = v;
}

// Cancel whatever is in flight. Safe to call when nothing is.
function abortStream() {
  if (inflight) { inflight.abort(); inflight = null; }
}

function setStatus(text, mode = 'ready') {
  const el = $('status-text');
  if (el) el.textContent = text;
  document.body.dataset.link = mode;
}

function updateContextUI(usage) {
  if (usage) {
    lastTokens = {
      prompt: usage.prompt_tokens || lastTokens.prompt,
      completion: usage.completion_tokens || lastTokens.completion,
      total: usage.total_tokens || ((usage.prompt_tokens || 0) + (usage.completion_tokens || 0)),
    };
  }
  const windowSize = Math.max(1024, Number(cfg.contextLength) || DEFAULTS.contextLength);
  const used = lastTokens.total || lastTokens.prompt || 0;
  const pct = Math.max(0, Math.min(100, Math.round((used / windowSize) * 100)));
  const lvl = String(Math.min(99, pct)).padStart(2, '0');

  if ($('lvl-val')) $('lvl-val').textContent = lvl;
  if ($('ctx-meter-fill')) $('ctx-meter-fill').style.width = `${pct}%`;
  if ($('ctx-detail')) {
    if (used > 0) {
      $('ctx-detail').textContent = `CTX ${used.toLocaleString()} / ${windowSize.toLocaleString()}  (${pct}%)`;
    } else {
      $('ctx-detail').textContent = `CTX — / ${windowSize.toLocaleString()}`;
    }
  }
}

// ── API ───────────────────────────────────────────────────────────────────────

function apiBase() {
  const ep = (cfg.endpoint || DEFAULTS.endpoint).replace(/\/$/, '');
  return ep || '/v1';
}

// "127.0.0.1:8642/v1" would silently resolve as a *relative* path and 404.
// Anything that isn't a relative path or an absolute URL gets http:// prefixed.
function normalizeEndpoint(ep) {
  ep = (ep || '').trim().replace(/\/+$/, '');
  if (!ep) return DEFAULTS.endpoint;
  if (ep.startsWith('/') || /^https?:\/\//i.test(ep)) return ep;
  return `http://${ep}`;
}

// The one place that decides whether a given endpoint+key actually works.
// Used by the status line, the first-run wizard, and the TEST button, so all
// three agree on what "linked" means.
async function checkEndpoint(endpoint = apiBase(), key = cfg.key) {
  const headers = {};
  if (key) headers['Authorization'] = `Bearer ${key}`;
  try {
    const res = await fetch(`${endpoint}/models`, { headers, cache: 'no-store' });
    if (!res.ok) {
      // Only surface JSON error bodies — an HTML 404 page would bury the status
      // in markup and tell neither a human nor an agent anything useful.
      let err = res.statusText;
      if ((res.headers.get('content-type') || '').includes('json')) {
        const raw = await res.text().catch(() => '');
        try { err = JSON.parse(raw)?.error?.message || raw || err; } catch { err = raw || err; }
      }
      const hint = res.status === 401 || res.status === 403 ? ' — CHECK API KEY' : '';
      return { ok: false, detail: `HTTP ${res.status}${hint}: ${String(err).slice(0, 140)}`, models: [] };
    }
    const data = await res.json().catch(() => ({}));
    const models = (data.data || []).map(m => m.id).filter(Boolean);
    return { ok: true, detail: models.length ? `${models.length} MODEL(S)` : 'UPSTREAM OK', models };
  } catch (e) {
    const local = endpoint.startsWith('/')
      ? ' — NO PROXY, RUN: python3 serve.py'
      : ' — UNREACHABLE OR CORS BLOCKED';
    return { ok: false, detail: `${e.message}${local}`, models: [] };
  }
}

function buildMessages(userText) {
  const msgs = [];
  // Two prompts, one message. The character's is who she is; cfg.system is the
  // user's standing instruction to whoever is answering, so it goes after and
  // survives a change of character. Joined rather than sent as two system
  // turns — several providers keep only the first.
  const persona = characterManifest?.characters?.[activeCharacter]?.prompt || '';
  const system = [persona, cfg.system].filter(Boolean).join('\n\n');
  if (system) msgs.push({ role: 'system', content: system });
  msgs.push(...history);
  msgs.push({ role: 'user', content: userText });
  return msgs;
}

function toolLabel(name = '') {
  const key = Object.keys(TOOL_LABELS).find(k => name.toLowerCase().includes(k));
  return key ? TOOL_LABELS[key] : TOOL_LABELS.default;
}

async function send(userText) {
  if (!userText.trim() || streaming) return;

  // The native Swift host owns durable memory. This event carries the user
  // turn without making the proxy or browser localStorage a second store.
  toSprite({ event: 'memory-user', text: userText });
  history.push({ role: 'user', content: userText });
  saveHistory();
  appendMessage('user', userText);
  setInputDisabled(true);
  setActivity(cfg.activity ? 'PROCESSING' : null);
  setStatus('THINKING', 'busy');
  setPortraitExpression('thinking');

  const bodyEl = appendMessage('assistant', '', true);

  const body = {
    model:    cfg.model || 'hermes-agent',
    messages: buildMessages(userText),
    stream:   true,
  };

  // ponytail: 0 used to mean "send nothing", but every provider then applies its
  // own small default (4096 or less) and long answers stop mid-paragraph. Ask
  // explicitly; 8192 is the largest value every current model accepts.
  body.max_tokens = cfg.maxTokens > 0 ? cfg.maxTokens : 8192;

  const headers = {
    'Content-Type': 'application/json',
    'X-Hermes-Session-Id': ensureSessionId(),
  };
  if (cfg.key) headers['Authorization'] = `Bearer ${cfg.key}`;

  let fullContent = '';
  let toolAccum = {};

  try {
    inflight = new AbortController();
    const res = await fetch(`${apiBase()}/chat/completions`, {
      method: 'POST', headers, body: JSON.stringify(body), signal: inflight.signal,
    });

    if (!res.ok) {
      const raw = await res.text().catch(() => res.statusText);
      let detail = raw;
      try { detail = JSON.parse(raw)?.error?.message || raw; } catch { /* not JSON */ }
      // 429 is "she is still answering the last one" — a state with a sentence
      // that already explains itself, not an HTTP failure to paste at the user.
      throw new Error(res.status === 429 ? detail : `HTTP ${res.status}: ${detail}`);
    }

    const reader = res.body.getReader();
    const dec = new TextDecoder();
    let buf = '';

    while (true) {
      const { done, value } = await reader.read();
      if (done) break;

      buf += dec.decode(value, { stream: true });
      const lines = buf.split('\n');
      buf = lines.pop();

      for (const line of lines) {
        if (!line.startsWith('data: ')) continue;
        const raw = line.slice(6).trim();
        if (raw === '[DONE]') continue;

        let chunk;
        try { chunk = JSON.parse(raw); } catch { continue; }

        if (chunk.usage) updateContextUI(chunk.usage);

        const delta = chunk.choices?.[0]?.delta;
        if (!delta) continue;

        if (delta.content) {
          fullContent += delta.content;
          // Markdown is re-parsed from the whole reply each paint, so painting
          // per chunk is quadratic — a long answer spends more time re-rendering
          // than it does arriving. 20fps is faster than anyone reads; the final
          // render after the loop is what guarantees nothing is left unpainted.
          const now = Date.now();
          if (now - lastPaint > 50) {
            lastPaint = now;
            bodyEl.innerHTML = renderMarkdown(fullContent);
            scrollBottom();
          }
          bodyEl.classList.add('stream-cursor');
          setStatus('STREAMING', 'busy');
        }

        if (delta.tool_calls && cfg.activity) {
          for (const tc of delta.tool_calls) {
            const idx = tc.index ?? 0;
            if (!toolAccum[idx]) toolAccum[idx] = { name: '', args: '' };
            if (tc.function?.name) toolAccum[idx].name += tc.function.name;
            if (tc.function?.arguments) toolAccum[idx].args += tc.function.arguments;
            if (toolAccum[idx].name) setActivity(toolLabel(toolAccum[idx].name));
          }
        }
      }
    }

    bodyEl.innerHTML = renderMarkdown(fullContent);
    bodyEl.classList.remove('stream-cursor');
    scrollBottom();
    setActivity(null);
    history.push({ role: 'assistant', content: fullContent || '(no content)' });
    saveHistory();
    setStatus('READY', 'ready');
    setTimeout(() => setPortraitExpression('neutral', false), 2500);
    // The host decides whether this warrants a bubble — it knows whether the
    // chat window is on screen right now and this page does not.
    toSprite({ event: 'reply', text: fullContent, mood: dominantExpression(fullContent),
               memoryUser: userText });

  } catch (err) {
    // An abort is the user cancelling — STOP, clearing, or switching backends.
    // That is not an error and should not put her in a sad face about it. What
    // did arrive before the stop is kept: half an answer is often the half you
    // wanted, and throwing it away was a second surprise on top of the first.
    if (err.name === 'AbortError') {
      bodyEl.classList.remove('stream-cursor');
      if (fullContent) {
        bodyEl.innerHTML = renderMarkdown(fullContent);
        history.push({ role: 'assistant', content: fullContent });
        saveHistory();
      } else {
        bodyEl.closest('.msg')?.remove();
        history.pop();
        saveHistory();
      }
      setActivity(null);
      setStatus('STANDBY', 'ready');
      return;
    }
    bodyEl.closest('.msg')?.remove();
    history.pop();
    saveHistory();
    appendError(err.message);
    setActivity(null);
    setStatus('ERROR', 'error');
    setPortraitExpression('sad');
    setTimeout(() => setPortraitExpression('neutral'), 3000);
  } finally {
    inflight = null;
    setInputDisabled(false);
    $('input').focus();
  }
}

// ── Settings panel ────────────────────────────────────────────────────────────

function populateModelSelect() {
  const sel = $('cfg-model-select');
  if (!sel) return;
  sel.innerHTML = '<option value="">— Select Model —</option>';
  // Default first, then whatever the server reported, plus the currently
  // configured model so a hand-typed id is never silently dropped from the list.
  const all = [...new Set([DEFAULTS.model, ...availableModels, cfg.model].filter(Boolean))];
  for (const m of all) {
    const opt = document.createElement('option');
    opt.value = m;
    opt.textContent = m;
    sel.appendChild(opt);
  }
  sel.value = cfg.model || '';
}

function setSettingsStatus(text, ok) {
  const el = $('settings-status');
  if (!el) return;
  el.textContent = text || '';
  el.className = 'settings-status' + (ok === true ? ' ok' : ok === false ? ' err' : '');
}

function openSettings() {
  $('cfg-name').value         = cfg.name;
  $('cfg-endpoint').value     = cfg.endpoint;
  $('cfg-key').value          = cfg.key;
  $('cfg-model').value        = cfg.model;
  $('cfg-system').value       = cfg.system;
  $('cfg-maxtokens').value    = cfg.maxTokens;
  $('cfg-context').value      = cfg.contextLength || DEFAULTS.contextLength;
  $('cfg-activity').checked   = cfg.activity;
  $('cfg-timestamps').checked = cfg.timestamps;
  // The provider cards are the direct backend's settings UI; hermes and
  // claude keep the advanced-only panel exactly as it was. The voice section
  // shows either way.
  const direct = activeBackend === 'direct';
  $('cfg-providers')?.classList.toggle('hidden', !direct);
  setSettingsStatus('');
  $('settings-panel').classList.remove('hidden');
  $('overlay').classList.remove('hidden');
  // Taken before loadProviders auto-selects the active card and the mirror
  // writes over the field — see endpointOnOpen's declaration.
  endpointOnOpen = $('cfg-endpoint').value.trim();
  if (direct) {
    // Renders the cards, selects the server's active provider, hydrates the
    // model dropdown and syncs the advanced endpoint mirror. The default
    // model list below is for the generic form, not this.
    loadProviders().then(() => afterProvidersShown(direct));
  } else {
    populateModelSelect();
    afterProvidersShown(direct);
  }
}

// The second half of openSettings, after the async provider render: voices
// and focus. Voice picks load from hermes-cfg like every other field.
async function afterProvidersShown(direct) {
  if ($('cfg-voice-engine')) $('cfg-voice-engine').value = cfg.voiceEngine || 'system';
  await fillVoiceIds($('cfg-voice-engine') ? $('cfg-voice-engine').value : 'system');
  // The one thing worth stealing focus for: the provider in use can't answer
  // until it has a key. keys.json remembers it once given, so this fires
  // until then and never again — ask once, remember; never nag.
  const activeRow = providerState.find(r => r.active);
  const askKey = direct && activeRow && pendingProvider === activeRow.id &&
    !activeRow.hasKey &&
    providersCatalog.some(p => p.id === activeRow.id && p.needsKey) &&
    $('provider-key-row') && !$('provider-key-row').hidden;
  (askKey && $('cfg-provider-key') ? $('cfg-provider-key') : $('cfg-name')).focus();
}

function closeSettings() {
  $('settings-panel').classList.add('hidden');
  $('overlay').classList.add('hidden');
}

// Read the form without saving — TEST and SAVE must agree on what's in it.
function readSettingsForm() {
  return {
    name:          $('cfg-name').value.trim(),        // blank = profile name
    endpoint:      normalizeEndpoint($('cfg-endpoint').value),
    key:           $('cfg-key').value.trim(),
    // The text field is authoritative; the dropdown writes into it on change.
    model:         $('cfg-model').value.trim() || $('cfg-model-select').value.trim() || DEFAULTS.model,
    system:        $('cfg-system').value.trim(),
    maxTokens:     Math.max(0, parseInt($('cfg-maxtokens').value) || 0),
    contextLength: Math.max(1024, parseInt($('cfg-context').value) || DEFAULTS.contextLength),
    activity:      $('cfg-activity').checked,
    timestamps:    $('cfg-timestamps').checked,
    // No cfg-provider input exists — the pick comes from the selected card.
    // Off the direct backend the block never renders, so pendingProvider is
    // '' and the merge below is a no-op on these three.
    provider:      pendingProvider || cfg.provider || '',
    voiceEngine:   $('cfg-voice-engine') ? $('cfg-voice-engine').value : 'system',
    voiceId:       $('cfg-voice-id') ? $('cfg-voice-id').value : '',
  };
}

async function testSettings() {
  const form = readSettingsForm();
  setSettingsStatus(`TESTING ${form.endpoint} …`, null);
  const r = await checkEndpoint(form.endpoint, form.key);
  setSettingsStatus(r.ok ? `LINK OK · ${r.detail}` : `FAILED · ${r.detail}`, r.ok);
  if (r.ok) {
    mergeModels(r.models);
    cfg.model = form.model;          // so populateModelSelect keeps a typed id
    populateModelSelect();
  }
}

async function applySettings() {
  const form = readSettingsForm();
  // The direct backend is configured on the SERVER, not in localStorage:
  // provider/key/model go to /api/direct, and chat keeps riding /v1 where
  // serve.py attaches them. A failure keeps the panel open and changes
  // nothing — a silent save the server never saw is the worst outcome here.
  if (activeBackend === 'direct') {
    const pid = form.provider || '';
    const entry = providersCatalog.find(p => p.id === pid);
    const row = providerState.find(r => r.id === pid);
    const base = ((row && row.base) || (entry && entry.base) || '').trim().replace(/\/+$/, '');
    // The advanced endpoint field only *mirrors* the selected provider's
    // base over values nobody claimed — blank, the proxy path, another
    // card's base, anything typed this session — so a value equal to it (or
    // the proxy path) is not a user edit: chat stays on /v1. A custom
    // endpoint carried in from a previous session is left untouched by the
    // cards and survives here the same way: the escape hatch of pointing
    // the browser straight at an endpoint.
    if (base && form.endpoint === base) form.endpoint = DEFAULTS.endpoint;
    const body = { model: form.model };
    if (pid) body.provider = pid;
    const typedKey = $('cfg-provider-key') ? $('cfg-provider-key').value.trim() : '';
    if (typedKey) body.key = typedKey;
    // The one provider without a catalog base (the generic OpenAI-compatible
    // slot) takes its endpoint from the advanced field — what it's for here.
    if (entry && !entry.base && form.endpoint !== DEFAULTS.endpoint) {
      body.base = form.endpoint;
    }
    const res = await fetch('/api/direct', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    }).catch(e => ({ ok: false, _err: e.message }));
    if (res._err || !res.ok) {
      const d = res._err ? {} : await res.json().catch(() => ({}));
      setSettingsStatus(`FAILED · ${d.error || d.detail || res._err || `HTTP ${res.status}`}`, false);
      return;
    }
    const d = await res.json().catch(() => ({}));
    if (d.ok === false) {
      setSettingsStatus(`FAILED · ${d.error || d.detail || 'not saved'}`, false);
      return;
    }
    if (d.provider) form.provider = d.provider;
    // The server holds it now; the field's placeholder is a promise.
    if ($('cfg-provider-key')) $('cfg-provider-key').value = '';
  }
  cfg = { ...cfg, ...form };
  // Reflect normalization back into the form so what you see is what was saved.
  $('cfg-endpoint').value  = cfg.endpoint;
  $('cfg-model').value     = cfg.model;
  $('cfg-maxtokens').value = cfg.maxTokens;
  if ($('cfg-context').value.trim()) $('cfg-context').value = cfg.contextLength;

  localStorage.setItem('hermes-firstrun', '1');
  saveConfig();
  syncNameChrome();
  // A number typed here belongs to the model it was typed for; an emptied field
  // is how you throw an override away and go back to what the provider says.
  const override = $('cfg-context').value.trim() ? cfg.contextLength : 0;
  if (!override) rememberContext(cfg.model, 0);
  applyModelContext(cfg.model, override);
  closeSettings();
  appendSystemMsg(`◆ Settings saved — ${cfg.model} @ ${cfg.endpoint}`);
  probeLink();
  // The dots and the active card just changed meaning — refresh them for the
  // next open. Fire-and-forget; the panel is closed.
  if (activeBackend === 'direct') loadProviders();
}

// ── Provider cards + voice ────────────────────────────────────────────────────
// The direct backend's half of the panel. The server holds the catalog and
// the keys (keys.json / Keychain); this block is a view on /api/providers
// plus a pending selection that becomes real only on SAVE. Every function
// guards its elements so a pre-Task-5 index.html degrades to the old panel
// instead of throwing.

function setProviderStatus(text, ok) {
  const el = $('provider-status');
  if (!el) return;
  el.textContent = text || '';
  // No shared base class on #provider-status — ok/err are all there is to say.
  el.className = ok === true ? 'ok' : ok === false ? 'err' : '';
}

// A saved key's row stays hidden — a "change key" link reveals it on demand,
// so the common case (key on file, just picking a model) has no password
// field shouting at you.
function ensureChangeKeyLink() {
  let link = $('provider-key-change');
  if (link || !$('provider-key-row')) return link;
  link = document.createElement('a');
  link.href = '#';
  link.id = 'provider-key-change';
  link.className = 'hidden';
  link.textContent = 'change key';
  link.addEventListener('click', e => {
    e.preventDefault();
    $('provider-key-row').hidden = false;
    $('cfg-provider-key')?.focus();
  });
  $('provider-key-row').parentNode.insertBefore(link, $('provider-key-row'));
  return link;
}

async function loadProviders() {
  const wrap = $('provider-cards');
  const data = await fetchProviders();
  if (!data) return;          // static page, no proxy — the cards stay empty
  if (!wrap) { updateQuickSwitch(); return; }   // pre-Task-5 panel: the switcher still wants the state
  wrap.innerHTML = '';
  for (const entry of providersCatalog) {
    const row = providerState.find(r => r.id === entry.id) || {};
    const linked = !!row.hasKey || !entry.needsKey;
    const card = document.createElement('div');
    // Dots: is-ok = has a key (or needs none), is-off = needs a key — those
    // are the only states the server knows; is-warn is reserved for a
    // verified-link state the probe deliberately doesn't persist.
    card.className = 'provider-card' + (row.active ? ' is-active' : '');
    card.dataset.pid = entry.id;
    card.setAttribute('role', 'option');
    card.tabIndex = 0;
    const dot = document.createElement('span');
    dot.className = `status-dot ${linked ? 'is-ok' : 'is-off'}`;
    dot.title = linked ? 'key on file (or none needed)' : 'needs a key';
    const name = document.createElement('span');
    name.className = 'provider-name';
    name.textContent = entry.label || entry.id;
    card.append(dot, name);
    if (row.model) {
      const model = document.createElement('span');
      model.className = 'provider-model';
      model.textContent = row.model;
      card.appendChild(model);
    }
    card.addEventListener('click', () => selectProvider(entry.id));
    card.addEventListener('keydown', e => {
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); selectProvider(entry.id); }
    });
    wrap.appendChild(card);
  }
  // Selection on open: the provider the server is actually answering with
  // (its truth), else this browser's last saved pick, else the first card.
  const activeRow = providerState.find(r => r.active);
  const fallback = providersCatalog.some(p => p.id === cfg.provider)
    ? cfg.provider : providersCatalog[0]?.id;
  const want = activeRow?.id || fallback;
  if (want) selectProvider(want);
  updateQuickSwitch();
}

// Both the panel and the header quick switcher read /api/providers; the fetch
// lives here once. providersCatalog/providerState are the page's only copy —
// hasKey flags cross, keys never do.
async function fetchProviders() {
  let data;
  try {
    const res = await fetch('/api/providers', { cache: 'no-store' });
    if (!res.ok) return null;
    data = await res.json();
  } catch { return null; }   // static page, no proxy
  providersCatalog = data.providers || [];
  providerState = data.state || [];
  return data;
}

function selectProvider(pid) {
  const entry = providersCatalog.find(p => p.id === pid);
  if (!entry) return;
  const prevPid = pendingProvider;
  pendingProvider = pid;
  const row = providerState.find(r => r.id === pid) || {};
  const needsKey = !!entry.needsKey;
  const hasKey = !!row.hasKey;

  for (const card of $('provider-cards').children) {
    card.classList.toggle('is-selected', card.dataset.pid === pid);
  }

  // The advanced endpoint field mirrors what the server would call — the
  // selected card and the form can't disagree — but only over a value nobody
  // claimed: empty, the default '/v1', the previous card's own base, or
  // anything typed since the panel opened (≠ the snapshot). A custom
  // endpoint carried in from a previous session is the advanced escape
  // hatch: left alone. A provider with no catalog base (the custom slot)
  // leaves whatever the user typed there too.
  const base = (row.base || entry.base || '').trim();
  const epField = $('cfg-endpoint');
  if (base && epField) {
    const prevRow = providerState.find(r => r.id === prevPid) || {};
    const prevEntry = providersCatalog.find(p => p.id === prevPid) || {};
    const prevBase = (prevRow.base || prevEntry.base || '').trim();
    const cur = epField.value.trim();
    if (!cur || cur === DEFAULTS.endpoint || cur === prevBase || cur !== endpointOnOpen) {
      epField.value = base;
    }
  }

  const keyRow = $('provider-key-row');
  const keyInput = $('cfg-provider-key');
  const changeLink = ensureChangeKeyLink();
  // Never carried across selections — a typed key is probed or saved,
  // never re-shown.
  if (keyInput) keyInput.value = '';
  const keyUrl = $('provider-key-url');
  if (keyUrl) {
    keyUrl.href = entry.keyURL || '#';
    keyUrl.classList.toggle('hidden', !entry.keyURL);
  }
  // Ask only when there's something to ask for: needsKey && !hasKey shows
  // the row; needsKey && hasKey hides it behind "change key"; keyless
  // providers show neither.
  if (keyRow) keyRow.hidden = !(needsKey && !hasKey);
  if (changeLink) changeLink.classList.toggle('hidden', !(needsKey && hasKey));
  setProviderStatus('');

  // The provider's remembered (or catalog-default) model is what the pending
  // selection would run. The text field is what SAVE reads, so it leads.
  const remembered = (row.model || entry.defaultModel || '').trim();
  if ($('cfg-model')) $('cfg-model').value = remembered;
  hydrateModels(pid);
}

async function hydrateModels(pid) {
  const sel = $('cfg-model-select');
  if (!sel) return;
  const entry = providersCatalog.find(p => p.id === pid) || {};
  const row = providerState.find(r => r.id === pid) || {};
  const remembered = (row.model || entry.defaultModel || '').trim();
  let models = [];
  try {
    const res = await fetch(`/api/direct/models?provider=${encodeURIComponent(pid)}`,
                            { cache: 'no-store' });
    const data = await res.json().catch(() => ({}));
    // A click on another card won the race: an out-of-date hydrate writes
    // nothing at all — not the dropdown, and never the status line.
    if (pid !== pendingProvider) return;
    if (!res.ok) {
      // The server's own words — "cannot reach provider", "invalid api key" —
      // land on the provider status line, not the global one: the failure
      // belongs to the card, not to the whole form.
      setProviderStatus(data.error || `HTTP ${res.status}`, false);
      return;
    }
    models = data.models || [];
  } catch {
    if (pid !== pendingProvider) return;   // same race, on a failed fetch
    setProviderStatus('NO PROXY, RUN: python3 serve.py', false);
    return;
  }
  const all = [...new Set([remembered, ...models].filter(Boolean))];
  sel.innerHTML = '';
  if (!all.length) {
    sel.innerHTML = '<option value="">— Select Model —</option>';
    return;
  }
  for (const m of all) {
    const opt = document.createElement('option');
    opt.value = m;
    opt.textContent = m;
    sel.appendChild(opt);
  }
  // Remembered/default rides first (and selected); the rest of the provider's
  // list follows. The text field already holds the same value, so the
  // text-wins SAVE rule lands here either way.
  sel.value = remembered || all[0];
}

// The TEST button on the key row: probe exactly what's typed (or the stored
// key when nothing is), without saving anything. /api/direct/probe keeps the
// provider's own verdict — 401 and its words come back as themselves.
async function testProviderKey() {
  const pid = pendingProvider;
  if (!pid) return;
  const entry = providersCatalog.find(p => p.id === pid);
  const typed = $('cfg-provider-key') ? $('cfg-provider-key').value.trim() : '';
  setProviderStatus(`TESTING ${(entry?.label || pid).toUpperCase()} …`, null);
  try {
    const res = await fetch('/api/direct/probe', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ provider: pid, key: typed }),
    });
    const data = await res.json().catch(() => ({}));
    // The probe answered about a card the user has since left: its verdict
    // belongs to that card — no status write, no class touch, nothing.
    if (pid !== pendingProvider) return;
    if (res.ok && data.ok) {
      setProviderStatus(`LINK OK · ${data.models} MODEL${data.models === 1 ? '' : 'S'}`, true);
    } else {
      setProviderStatus(`FAILED · ${data.error || `HTTP ${res.status}`}`, false);
    }
  } catch (e) {
    if (pid !== pendingProvider) return;   // same race, on a failed fetch
    setProviderStatus(`FAILED · ${e.message}`, false);
  }
}

// ── Header quick switcher ─────────────────────────────────────────────────────
// One-click provider/model switching without opening CONFIGURATION. Direct
// backend only — hermes and claude keep /backend and /model, so the button is
// hidden off direct, and every path that can change the backend (the /backend
// handler, the skin-config hydrate, every providers reload) re-runs
// updateQuickSwitch().
//
// The switcher is a second view on the panel's /api/providers state, not a
// second truth: the menu repaints from providersCatalog/providerState, a pick
// POSTs /api/direct, and only on the server's ok does the label move — a
// failed switch changes nothing on screen except an err system line quoting
// the server.

const QS_LABEL_MAX = 24;
let qsBootstrapped = false;   // the first-paint providers fetch happens once per load
let qsSeq = 0;                // menu render generation — late async work checks this
let qsLastSig = '';           // last rendered state signature (no-flicker guard)
let qsSaving = false;         // a /api/direct save is in flight — pick handlers no-op

function quickSwitchIsOpen() {
  const m = $('quick-switch-menu');
  return !!m && !m.hidden;
}

// "Provider Label · model", hard-truncated so the header row never reflows;
// CSS text-overflow is only the backstop for fonts that meter differently.
function quickSwitchLabel() {
  const activeRow = providerState.find(r => r.active)
    || providerState.find(r => r.id === cfg.provider);
  const entry = activeRow ? providersCatalog.find(p => p.id === activeRow.id) : null;
  const label = (entry && entry.label) || (activeRow && activeRow.label) || '';
  // cfg.model only leads while the server hasn't spoken yet — an active row's
  // empty model is the truth ("provider not configured yet"), not a gap to fill.
  const model = activeRow ? (activeRow.model || '').trim() : (cfg.model || '');
  const text = label && model ? `${label} · ${model}` : (label || model || 'DIRECT');
  return text.length > QS_LABEL_MAX ? text.slice(0, QS_LABEL_MAX - 1) + '…' : text;
}

function updateQuickSwitch() {
  const btn = $('quick-switch');
  if (!btn) return;                        // pre-Task-8 index.html
  if (activeBackend !== 'direct') {
    btn.hidden = true;
    quickSwitchClose();
    return;
  }
  btn.hidden = false;
  if (!providerState.length) {
    // The panel may never get opened, so the button fetches its own truth —
    // once per load; later opens and saves re-read the server anyway.
    if (!qsBootstrapped) {
      qsBootstrapped = true;
      fetchProviders().then(d => {
        // A failed/empty first fetch must NOT re-call updateQuickSwitch() from
        // here — that's an unbounded hammer loop while /api/providers is down.
        // The external triggers (the /backend handler, hydrateFromProxy's
        // refresh, panel opens) already re-attempt, so leave qsBootstrapped
        // false and let the next genuine state change retry.
        if (!(d && (d.state || []).length)) qsBootstrapped = false;
        else if (activeBackend === 'direct') updateQuickSwitch();
      });
    }
  }
  btn.textContent = quickSwitchLabel();
}

function quickSwitchClose() {
  const menu = $('quick-switch-menu');
  if (!menu || menu.hidden) return;
  qsSeq++;   // anything still awaiting a fetch now answers into a closed menu — drop it
  menu.hidden = true;
  menu.innerHTML = '';
  qsLastSig = '';   // closed menus don't carry a signature into the next open
  $('quick-switch')?.setAttribute('aria-expanded', 'false');
}

async function quickSwitchToggle() {
  if (quickSwitchIsOpen()) { quickSwitchClose(); return; }
  const menu = $('quick-switch-menu');
  const btn = $('quick-switch');
  if (!menu || !btn || activeBackend !== 'direct') return;
  const seq = ++qsSeq;
  menu.hidden = false;
  btn.setAttribute('aria-expanded', 'true');
  // Re-read the server's truth on every open, then repaint only if it moved —
  // a steady-state open shows the existing rows untouched, no flicker.
  await fetchProviders();
  if (seq !== qsSeq || menu.hidden) return;   // closed (or re-opened) mid-flight
  const repainted = renderQuickSwitchMenu();
  if (!repainted) {
    // Rows stand, but the active provider's model list still gets a fresh read.
    const sub = menu.querySelector('.qs-models');
    const activeRow = providerState.find(r => r.active);
    if (sub && activeRow) hydrateQuickSwitchModels(activeRow.id, sub, seq);
  }
}

// One row per catalog provider. Linked rows (key on file, or no key needed)
// switch on click; keyless rows are greyed pointers at the panel. Under the
// active provider's row rides the indented model list, fetched the same way
// the panel does. Returns whether the menu was actually rebuilt.
function renderQuickSwitchMenu() {
  const menu = $('quick-switch-menu');
  if (!menu) return false;
  const sig = JSON.stringify([
    providersCatalog.map(p => [p.id, p.label, !!p.needsKey, p.defaultModel || '']),
    providerState.map(r => [r.id, !!r.hasKey, r.model || '', !!r.active]),
  ]);
  if (sig === qsLastSig && menu.childElementCount) return false;   // unchanged — no flicker
  qsLastSig = sig;
  const seq = qsSeq;
  menu.innerHTML = '';
  if (!providersCatalog.length) {
    const note = document.createElement('div');
    note.className = 'qs-note';
    note.textContent = 'NO PROVIDER DATA — RUN: python3 serve.py';
    menu.appendChild(note);
  }
  for (const entry of providersCatalog) {
    const row = providerState.find(r => r.id === entry.id) || {};
    const linked = !!row.hasKey || !entry.needsKey;
    const el = document.createElement('div');
    el.className = 'qs-row qs-provider' + (row.active ? ' is-active' : '');
    el.dataset.pid = entry.id;
    el.setAttribute('role', 'option');
    el.setAttribute('aria-selected', row.active ? 'true' : 'false');
    const dot = document.createElement('span');
    dot.className = `status-dot ${linked ? 'is-ok' : 'is-off'}`;
    dot.title = linked ? 'key on file (or none needed)' : 'needs a key';
    const name = document.createElement('span');
    name.className = 'provider-name';
    name.textContent = entry.label || entry.id;
    el.append(dot, name);
    if (row.model) {
      const model = document.createElement('span');
      model.className = 'provider-model';
      model.textContent = row.model;
      el.appendChild(model);
    }
    if (linked) {
      el.tabIndex = 0;
      el.addEventListener('click', () => quickSwitchPickProvider(entry.id));
      el.addEventListener('keydown', e => {
        if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); quickSwitchPickProvider(entry.id); }
      });
    } else {
      // A keyless provider is a pointer at the panel, not a switch target.
      el.classList.add('is-disabled');
      el.setAttribute('aria-disabled', 'true');
      el.title = 'needs a key — open CFG';
    }
    menu.appendChild(el);
    if (row.active) {
      const sub = document.createElement('div');
      sub.className = 'qs-models';
      menu.appendChild(sub);
      hydrateQuickSwitchModels(entry.id, sub, seq);
    }
  }
  const footer = document.createElement('div');
  footer.className = 'qs-row qs-settings';
  footer.tabIndex = 0;
  footer.setAttribute('role', 'option');
  footer.textContent = '⚙ Settings…';
  const toSettings = () => { quickSwitchClose(); openSettings(); };
  footer.addEventListener('click', toSettings);
  footer.addEventListener('keydown', e => {
    if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); toSettings(); }
  });
  menu.appendChild(footer);
  return true;
}

// The indented model list under the active provider's row. Same discipline as
// the panel's hydrateModels: a no-store read (the server holds the real
// cache), the remembered/default model first, and a late answer writes
// nothing — the menu may have closed or re-rendered underneath it.
async function hydrateQuickSwitchModels(pid, sub, seq) {
  const entry = providersCatalog.find(p => p.id === pid) || {};
  const row = providerState.find(r => r.id === pid) || {};
  const current = (row.model || entry.defaultModel || '').trim();
  let models = [];
  let note = '';
  try {
    const res = await fetch(`/api/direct/models?provider=${encodeURIComponent(pid)}`,
                            { cache: 'no-store' });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) note = data.error || `HTTP ${res.status}`;   // the server's own words
    else models = data.models || [];
  } catch { note = 'NO PROXY, RUN: python3 serve.py'; }
  if (seq !== qsSeq || !quickSwitchIsOpen() || !sub.isConnected) return;   // stale
  sub.innerHTML = '';
  if (note) {
    const el = document.createElement('div');
    el.className = 'qs-note';
    el.textContent = note;
    sub.appendChild(el);
  }
  const all = [...new Set([current, ...models].filter(Boolean))];
  if (!all.length && !note) {
    // A healthy answer with no models isn't an error (no qs-note red) — one
    // dim, inert row so the rail doesn't render as an unexplained gap.
    const el = document.createElement('div');
    el.className = 'qs-row qs-model is-disabled';
    el.setAttribute('aria-disabled', 'true');
    el.textContent = 'NO MODELS LISTED — SET ONE IN CFG';
    sub.appendChild(el);
  }
  for (const m of all) {
    const el = document.createElement('div');
    el.className = 'qs-row qs-model' + (m === current ? ' is-current' : '');
    el.setAttribute('role', 'option');
    el.tabIndex = 0;
    el.textContent = m;
    el.addEventListener('click', () => quickSwitchPickModel(pid, m));
    el.addEventListener('keydown', e => {
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); quickSwitchPickModel(pid, m); }
    });
    sub.appendChild(el);
  }
}

// The one POST both row kinds make. Label and local state move only on the
// server's ok — a failure is an err system line quoting the server, and the
// menu stays open for a second try. While a save is in flight the button is
// disabled, qsSaving makes both pick handlers no-op (keyboard Enter rides
// them), and the menu wears .is-saving — pointer-events: none plus a dim —
// so a double-click or a hop to another row can't fire overlapping saves.
async function quickSwitchSave(body) {
  const btn = $('quick-switch');
  const menu = $('quick-switch-menu');
  qsSaving = true;
  if (btn) btn.disabled = true;
  if (menu) menu.classList.add('is-saving');
  let res;
  try {
    try {
      res = await fetch('/api/direct', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      });
    } catch (e) { res = { _err: e.message }; }
    const d = res._err ? {} : await res.json().catch(() => ({}));
    if (res._err || !res.ok || d.ok === false) {
      // An ok:false with no message is a refusal, not an HTTP failure — don't
      // dress it up as "HTTP 200".
      appendSystemErr(`◆ ${d.error || d.detail || res._err || (res.ok ? 'SWITCH REFUSED' : `HTTP ${res.status}`)}`);
      return null;
    }
    // d is the server's post-save snapshot ({ok, provider, model, …}) — fold it
    // back into the local view rather than trusting what was clicked.
    const pid = d.provider || body.provider;
    cfg.provider = pid;
    for (const r of providerState) r.active = r.id === pid;
    if (d.model) {
      cfg.model = d.model;
      const row = providerState.find(r => r.id === pid);
      if (row) row.model = d.model;
    }
    saveConfig();
    if (d.model) applyModelContext(d.model);   // the LVL meter prices the new model
    updateQuickSwitch();
    // The menu may re-open immediately — resync from the server so it draws the
    // truth, and let the signature guard decide whether to repaint.
    fetchProviders().then(() => { if (activeBackend === 'direct') updateQuickSwitch(); });
    return d;
  } finally {
    qsSaving = false;
    if (btn) btn.disabled = false;
    if (menu) menu.classList.remove('is-saving');
  }
}

async function quickSwitchPickProvider(pid) {
  if (qsSaving) return;   // an in-flight save owns the menu — row-hopping no-ops
  const entry = providersCatalog.find(p => p.id === pid);
  if (!entry) return;
  const row = providerState.find(r => r.id === pid) || {};
  if (row.active) { quickSwitchClose(); return; }   // already answering; its models are right below
  const prevRow = providerState.find(r => r.active);
  const prevEntry = prevRow ? providersCatalog.find(p => p.id === prevRow.id) : null;
  const prevLabel = (prevEntry && prevEntry.label) || (prevRow && prevRow.label) || '';
  const model = (row.model || entry.defaultModel || '').trim();
  const d = await quickSwitchSave({ provider: pid, ...(model ? { model } : {}) });
  if (!d) return;
  quickSwitchClose();
  const label = entry.label || pid;
  const nowModel = d.model || model;   // '' when the provider has none (e.g. fresh ollama)
  appendSystemMsg(prevLabel && prevLabel !== label
    ? `◆ Provider: ${prevLabel} → ${label}${nowModel ? ` · ${nowModel}` : ''}`
    : `◆ Provider: ${label}${nowModel ? ` · ${nowModel}` : ''}`);
}

async function quickSwitchPickModel(pid, model) {
  if (qsSaving) return;   // an in-flight save owns the menu — row-hopping no-ops
  const row = providerState.find(r => r.id === pid) || {};
  const previous = (row.model || cfg.model || '').trim();
  if (model === previous) { quickSwitchClose(); return; }
  const d = await quickSwitchSave({ provider: pid, model });
  if (!d) return;
  quickSwitchClose();
  appendSystemMsg(`◆ Model: ${previous} → ${d.model || model}`);
}

function wireQuickSwitch() {
  const btn = $('quick-switch');
  const menu = $('quick-switch-menu');
  if (!btn || !menu) return;   // pre-Task-8 index.html
  btn.setAttribute('aria-haspopup', 'listbox');
  btn.setAttribute('aria-controls', 'quick-switch-menu');
  btn.setAttribute('aria-expanded', 'false');
  menu.setAttribute('role', 'listbox');
  menu.setAttribute('aria-label', 'Provider and model');
  btn.addEventListener('click', e => {
    e.stopPropagation();       // this click is the opener, never click-outside
    quickSwitchToggle();
  });
  // Arrows walk the enabled options; Enter/Space ride each row's own handler —
  // the same idiom the provider cards use, extended with arrow movement.
  menu.addEventListener('keydown', e => {
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
    e.preventDefault();
    const items = [...menu.querySelectorAll('[role="option"]:not(.is-disabled)')];
    if (!items.length) return;
    const i = items.indexOf(document.activeElement);
    const next = e.key === 'ArrowDown'
      ? items[(i + 1) % items.length]
      : items[(i - 1 + items.length) % items.length];
    next.focus();
  });
  document.addEventListener('click', e => {
    if (menu.hidden) return;
    if (menu.contains(e.target) || btn.contains(e.target)) return;
    quickSwitchClose();
  });
}

// Voice preview. Two sources: the browser's own speechSynthesis (free, always
// there) and the speech servers serve.py knows from .data/endpoints.json.
// The pick persists in hermes-cfg like every other setting.

// A voice demo, not a greeting — a preview line names no names.
const PREVIEW_LINE = 'This is how I sound.';

function systemVoices() {
  if (!('speechSynthesis' in window)) return [];
  return speechSynthesis.getVoices()
    .map(v => ({ id: v.voiceURI || v.name, label: `${v.name} · ${v.lang}` }));
}

async function fillVoiceIds(engine) {
  const sel = $('cfg-voice-id');
  if (!sel) return;
  const wanted = sel.value || cfg.voiceId || '';
  let voices = [];
  if (engine === 'system') {
    // Chrome fills the list lazily; wireProviderPanel refills on
    // voiceschanged, which is also why a stale wanted id may not exist yet.
    voices = systemVoices();
  } else {
    try {
      const res = await fetch('/api/voices', { cache: 'no-store' });
      if (res.ok) {
        const data = await res.json();
        voices = (data.voices || []).filter(v => v.engine === engine)
          .map(v => ({ id: String(v.id), label: String(v.label || v.id) }));
      }
    } catch { /* static page — the server half of the catalog is absent */ }
  }
  sel.innerHTML = '';
  if (!voices.length) {
    const opt = document.createElement('option');
    opt.value = '';
    opt.textContent = engine === 'system'
      ? '— default voice —'
      : `— no ${engine} voices (is its server up? see .data/endpoints.json) —`;
    sel.appendChild(opt);
    return;
  }
  for (const v of voices) {
    const opt = document.createElement('option');
    opt.value = v.id;
    opt.textContent = v.label;
    sel.appendChild(opt);
  }
  if (wanted && voices.some(v => v.id === wanted)) sel.value = wanted;
}

async function previewVoice() {
  const engine = $('cfg-voice-engine') ? $('cfg-voice-engine').value : 'system';
  const vid = $('cfg-voice-id') ? $('cfg-voice-id').value : '';
  if (engine === 'system') {
    // The widget's webview has no separate speech bridge — spriteBridge
    // carries faces, not audio — so both shells speak through the page.
    if (!('speechSynthesis' in window)) {
      setSettingsStatus('PREVIEW FAILED · NO SYSTEM VOICES HERE', false);
      return;
    }
    const utter = new SpeechSynthesisUtterance(PREVIEW_LINE);
    const voice = speechSynthesis.getVoices().find(v => (v.voiceURI || v.name) === vid);
    if (voice) utter.voice = voice;
    speechSynthesis.cancel();   // a second PREVIEW restarts instead of queueing
    speechSynthesis.speak(utter);
    return;
  }
  // kokoro / voicebox: serve.py forwards to the configured speech server.
  // The reply is the audio itself, or JSON saying why not — surfaced on the
  // global status line because it's a panel-level action, not a card's.
  setSettingsStatus('SYNTHESIZING …', null);
  try {
    const res = await fetch('/v1/audio/speech', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ input: PREVIEW_LINE, engine, ...(vid ? { voice: vid } : {}) }),
    });
    if (!res.ok) {
      let msg = `HTTP ${res.status}`;
      if ((res.headers.get('content-type') || '').includes('json')) {
        const d = await res.json().catch(() => null);
        msg = (d && (d.error?.message || (typeof d.error === 'string' && d.error) || d.message)) || msg;
      }
      setSettingsStatus(`PREVIEW FAILED · ${msg}`, false);
      return;
    }
    const url = URL.createObjectURL(await res.blob());
    const audio = new Audio(url);
    const revoke = () => URL.revokeObjectURL(url);
    audio.onended = revoke;
    audio.onerror = revoke;   // a decode failure never reaches onended
    try {
      await audio.play();
    } catch (e) {
      revoke();               // a rejected play() never reaches onended either
      throw e;                // the outer catch words the status line
    }
    setSettingsStatus('');
  } catch (e) {
    setSettingsStatus(`PREVIEW FAILED · ${e.message}`, false);
  }
}

function wireProviderPanel() {
  if (!$('provider-cards')) return;
  $('provider-test')?.addEventListener('click', testProviderKey);
  $('cfg-voice-engine')?.addEventListener('change', e => fillVoiceIds(e.target.value));
  $('cfg-voice-test')?.addEventListener('click', previewVoice);
  if ('speechSynthesis' in window) {
    speechSynthesis.onvoiceschanged = () => {
      if (($('cfg-voice-engine')?.value || 'system') === 'system') fillVoiceIds('system');
    };
  }
}

// ── Input auto-resize ─────────────────────────────────────────────────────────

function autoResize(el) {
  el.style.height = 'auto';
  el.style.height = Math.min(el.scrollHeight, 100) + 'px';
}

// ── First-run wizard ───────────────────────────────────────────────────────────

function checkFirstRun() {
  return localStorage.getItem('hermes-firstrun') !== '1';
}

async function runFirstRunWizard() {
  const r = await checkEndpoint();

  // Proxy (or a directly reachable endpoint) already answers — nothing to ask.
  if (r.ok) {
    mergeModels(r.models);
    localStorage.setItem('hermes-firstrun', '1');
    const welcome = document.querySelector('#welcome');
    if (welcome) {
      welcome.innerHTML = `
        <p class="welcome-name">${escHtml(displayName())}</p>
        <p class="ready-text">Configuration auto-detected.<br>
        Profile: <strong>${escHtml(activeProfile)}</strong> · Linked &amp; ready.<br>
        Awaiting your command<span class="blink">…</span></p>
        <p class="endpoint-hint">ENDPOINT: ${escHtml(cfg.endpoint)} · ${escHtml(r.detail)}</p>
      `;
    }
    return;
  }

  // Nothing answered — open CONFIGURATION and say exactly why.
  openSettings();
  setSettingsStatus(`FIRST RUN · ${r.detail}`, false);
}

// ── Slash commands ────────────────────────────────────────────────────────────

// One entry per command — name, aliases, usage and handler declared together.
//
// This replaced a prefix matcher that resolved any unique abbreviation, so
// `/n`, `/ne` and `/new` were three strings meaning one thing and nothing said
// which was the real name. Aliases are now spelled out where they earn their
// place, and lookup is exact: a command has one definition and a known set of
// names, rather than a name plus every prefix of it.
//
// `backends` limits a command to the backends it makes sense on; omit it for
// commands that work everywhere.
const COMMANDS = [
  {
    name: 'help',
    aliases: ['?', 'commands'],
    usage: '/help',
    desc: 'List the commands available right now',
    run: cmdHelp,
  },
  {
    name: 'new',
    aliases: ['clear', 'reset'],
    usage: '/new',
    desc: 'Clear the conversation and start fresh',
    run: cmdClear,
  },
  {
    name: 'remember',
    aliases: [],
    usage: '/remember <text>',
    desc: 'Save an explicit memory in the native Swift app',
    run: cmdRemember,
  },
  {
    name: 'imagine',
    aliases: ['image'],
    usage: '/imagine <prompt>',
    desc: 'Generate an image with the selected OpenRouter model',
    run: cmdImagine,
  },
  {
    name: 'backend',
    aliases: [],
    usage: '/backend [hermes|claude]',
    desc: 'Show or switch which agent answers',
    run: cmdBackend,
  },
  {
    name: 'profile',
    aliases: [],
    usage: '/profile [name]',
    desc: 'Show or switch which Hermes profile answers',
    run: cmdProfile,
    backends: ['hermes'],
  },
  {
    name: 'character',
    aliases: ['char'],
    usage: '/character [name]',
    desc: 'Show or switch the on-screen character',
    run: cmdCharacter,
  },
  {
    name: 'dance',
    aliases: ['emotes'],
    usage: '/dance',
    desc: 'Cycle her through every expression — for checking the artwork',
    run: cmdDance,
  },
  {
    name: 'cwd',
    aliases: ['folder'],
    usage: '/cwd [path]',
    desc: 'Show or change the folder Claude Code works in',
    run: cmdCwd,
    backends: ['claude'],
  },
  {
    name: 'model',
    aliases: [],
    usage: '/model [name]',
    desc: 'Show or change the current model',
    run: cmdModel,
    backends: ['hermes'],
  },
  {
    name: 'learn',
    aliases: ['skill'],
    usage: '/learn <skill-name>',
    desc: 'Load a skill into the agent session',
    run: cmdLearn,
    backends: ['hermes'],
  },
];

// name/alias → definition. Built from the table, then again whenever the
// user's own commands arrive — they are added to the same list, so /help and
// the footer hint list them without knowing where they came from.
const COMMAND_NAMES = new Map();
function indexCommands() {
  COMMAND_NAMES.clear();
  for (const cmd of COMMANDS) {
    for (const n of [cmd.name, ...cmd.aliases]) COMMAND_NAMES.set(n, cmd);
  }
}
indexCommands();

// The commands added in the widget's Features window. The proxy holds the
// list and does the calling — the page only needs to know the names.
async function loadCustomCommands() {
  let list = [];
  try {
    const res = await fetch('/api/commands', { cache: 'no-store' });
    if (!res.ok) return;
    ({ commands: list = [] } = await res.json());
  } catch { return; }   // no proxy (file:// or widget) — no custom commands

  // Replace rather than append: this runs again after a reload, and a second
  // copy of /wiki would shadow the edited one.
  for (let i = COMMANDS.length - 1; i >= 0; i--) {
    if (COMMANDS[i].custom) COMMANDS.splice(i, 1);
  }
  for (const entry of list) {
    if (COMMAND_NAMES.has(entry.name)) continue;  // a built-in wins its own name
    COMMANDS.push({
      name: entry.name,
      aliases: [],
      custom: true,
      usage: `/${entry.name}${entry.url.includes('{}') ? ' <text>' : ''}`,
      desc: entry.phrase ? `Your command — also “${entry.phrase} …”` : 'Your command',
      run: (args) => runCustomCommand(entry.name, args),
    });
  }
  indexCommands();
  syncCommandHint();
}

async function runCustomCommand(name, args) {
  appendSystemMsg(`◆ /${name}…`);
  try {
    const res = await fetch(`/api/command-run?name=${encodeURIComponent(name)}`
                            + `&q=${encodeURIComponent(args || '')}`, { cache: 'no-store' });
    const data = await res.json();
    appendSystemMsg(`◆ ${data.text || 'No answer.'}`);
  } catch {
    appendSystemMsg(`◆ /${name} didn't answer.`);
  }
}

function commandAvailable(cmd) {
  return !cmd.backends || cmd.backends.includes(activeBackend);
}

function cmdRemember(args) {
  const text = (args || '').trim();
  if (!text) { appendSystemMsg('◆ Usage: /remember <what Vera should keep>'); return; }
  if (!WIDGET) {
    appendSystemMsg('◆ Durable memory belongs to the native Swift Vera Agent app.');
    return;
  }
  toSprite({ event: 'memory-user', text: `/remember ${text}` });
}

function cmdImagine(args) {
  const text = (args || '').trim();
  if (!text) { appendSystemMsg('◆ Usage: /imagine <what to draw>'); return; }
  if (!WIDGET) {
    appendSystemMsg('◆ Image generation belongs to the native Swift Vera Agent app.');
    return;
  }
  toSprite({ event: 'generate-image', text });
}

function cmdClear() {
  // Cancel anything still streaming before emptying the page under it.
  // Without this the in-flight reply keeps writing into a detached node and
  // then pushes its turn onto a history that was just cleared.
  abortStream();
  history = [];
  saveHistory();
  lastTokens = { prompt: 0, completion: 0, total: 0 };
  sessionId = '';
  localStorage.removeItem('hermes-session-id');
  updateContextUI();
  setPortraitExpression('neutral');
  setStatus('STANDBY', 'ready');
  showTranscript('Session cleared.');
  appendSystemMsg('◆ Session cleared.');
  toSprite({ event: 'memory-new' });
}

async function cmdModel(args) {
  // /model with no args = show current model + available models
  // /model NAME = switch model
  if (!args || !args.trim()) {
    let msg = `◆ Current model: ${cfg.model}\n`;
    if (availableModels.length > 0) {
      msg += '◆ Available models:\n';
      for (const m of availableModels) {
        const marker = m === cfg.model ? ' ←' : '';
        msg += `  • ${m}${marker}\n`;
      }
    } else {
      msg += '◆ No models detected from server. Try: /model <name>';
    }
    appendSystemMsg(msg);
    return;
  }

  const newModel = args.trim();
  // Same contract as /character: reject what we know is wrong, allow anything
  // when the server never told us what exists (direct mode, offline probe).
  if (availableModels.length && !availableModels.includes(newModel)) {
    appendSystemMsg(`\u25c6 No such model: ${newModel}\n\u25c6 Available: ${availableModels.join(', ')}`);
    return;
  }
  const oldModel = cfg.model;
  cfg.model = newModel;
  saveConfig();
  await applyModelContext(newModel);
  appendSystemMsg(`◆ Model switched: ${oldModel} → ${newModel}`
                  + `\n◆ Context window: ${cfg.contextLength.toLocaleString()} tokens`);
}

function cmdLearn(args) {
  // /learn with no args = show usage
  // /learn SKILL_NAME = send a message to the agent to load the skill
  if (!args || !args.trim()) {
    appendSystemMsg('◆ Usage: /learn <skill-name>\n◆ Example: /learn hermes-agent');
    return;
  }

  const skillName = args.trim();
  // Send a message to the agent requesting it to load the skill
  const msg = `[SYSTEM: The user has invoked the "${skillName}" skill, indicating they want you to follow its instructions.]`;
  // Show it as a user command, not in the message log
  appendSystemMsg(`◆ Loading skill: ${skillName}...`);
  send(msg);
}

// Model choice is per backend — "hermes-agent-large" means nothing to Claude
// Code, and claude-code means nothing to Hermes.
function rememberModel(backend, model) {
  if (!backend || !model) return;
  try {
    const all = JSON.parse(localStorage.getItem('hermes-model-by-backend') || '{}');
    all[backend] = model;
    localStorage.setItem('hermes-model-by-backend', JSON.stringify(all));
  } catch { /* storage unavailable — fall back to the server's default */ }
}

function recallModel(backend) {
  try {
    return JSON.parse(localStorage.getItem('hermes-model-by-backend') || '{}')[backend] || '';
  } catch { return ''; }
}

// The footer hint, built from the table so it cannot advertise a command that
// does not exist or omit one that does.
function syncCommandHint() {
  const el = $('cmd-list');
  if (!el) return;
  el.textContent = COMMANDS.filter(commandAvailable).map(c => `/${c.name}`).join(' ');
}

function cmdHelp() {
  let msg = '◆ Commands:\n';
  for (const cmd of COMMANDS) {
    if (!commandAvailable(cmd)) continue;
    const alt = cmd.aliases.length ? `  (also /${cmd.aliases.join(', /')})` : '';
    msg += `  ${cmd.usage.padEnd(26)} ${cmd.desc}${alt}\n`;
  }
  const hidden = COMMANDS.filter(c => !commandAvailable(c));
  if (hidden.length) {
    msg += `◆ Not on this backend: /${hidden.map(c => c.name).join(', /')}\n`;
  }
  if (activeBackend === 'claude') {
    msg += "◆ Anything else starting with / goes to Claude Code as its own command.";
  }
  appendSystemMsg(msg);
}

// Every expression in turn, far enough apart to watch each one arrive and
// settle. A rendered character has eight faces and eight reactions in it and no
// way to see them but saying the right thing to her and hoping; this is the
// route that does not involve talking her into a mood.
//
// It drives `setPortraitExpression`, which is the same path the emoji sniffer
// uses, so it exercises the real thing on both surfaces at once — the portrait
// and, over the bridge, the widget's own sprite on the desktop.
const DANCE = ['happy', 'excited', 'surprised', 'sad', 'annoyed', 'thinking', 'blush'];
// A full swap is now an exit plus an entrance — 12 frames out at 1.6x and 12
// back in at 24fps, about 810ms — so this has to clear that to leave any beat
// at all on the pose she lands in.
const DANCE_MS = 1200;
let danceStep = null;

function stopDance() {
  if (danceStep) clearTimeout(danceStep);
  danceStep = null;
}

async function cmdDance() {
  // Re-running restarts rather than overlapping: two of these interleaved would
  // set expressions faster than either could finish.
  const running = danceStep !== null;
  stopDance();
  if (running) {
    setPortraitExpression('neutral');
    appendSystemMsg('◆ Stopped.');
    return;
  }
  appendSystemMsg(`◆ ${DANCE.join(' · ')} · neutral`);
  let i = 0;
  const next = () => {
    if (i >= DANCE.length) {
      danceStep = null;
      setPortraitExpression('neutral');
      return;
    }
    setPortraitExpression(DANCE[i++]);
    danceStep = setTimeout(next, DANCE_MS);
  };
  next();
}

async function cmdCharacter(args) {
  const want = (args || '').trim().toLowerCase();
  const all = characterManifest?.characters;

  if (!all) {
    appendSystemMsg('◆ No characters.json loaded — using the built-in character.');
    return;
  }

  const names = Object.keys(all);
  if (!want) {
    const list = names
      .map(n => `${n === activeCharacter ? '▸' : ' '} ${n}${all[n].label ? ` (${all[n].label})` : ''}`)
      .join('\n');
    appendSystemMsg(`◆ Character: ${activeCharacter}\n${list}`);
    return;
  }

  if (!all[want]) {
    appendSystemMsg(`◆ No such character: ${want}\n◆ Available: ${names.join(', ')}`);
    return;
  }

  const previous = activeCharacter;
  appendSystemMsg(`◆ Character: ${previous} → ${want}`);
  await switchCharacter(want);
}

// Where the agent is allowed to work — the single most consequential setting on
// this backend, and the one with no way to reach it before. The CLI reads and
// writes files there, so a default of "wherever serve.py happens to live" meant
// the widget's agent worked inside its own app bundle, on a copy of itself that
// the next build deletes.
async function cmdCwd(args) {
  const want = (args || '').trim();
  try {
    const res = want
      ? await fetch('/api/backend', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ cwd: want }),
        })
      : await fetch('/api/backend', { cache: 'no-store' });
    const d = await res.json();
    if (!res.ok || (want && !d.ok)) {
      appendSystemMsg(`◆ ${d.detail || 'Could not change the working folder.'}`);
      return;
    }
    if (!want) {
      appendSystemMsg(`◆ Working folder: ${d.cwd}\n◆ Permissions: ${d.permissionMode}`);
      return;
    }
    // The CLI's session is bound to the folder it was started in, so moving
    // folders starts a new conversation on both sides rather than resuming the
    // old one somewhere it no longer makes sense.
    history = [];
    saveHistory();
    showTranscript();
    appendSystemMsg(`◆ Working folder: ${d.cwd}\n◆ New conversation — the last one belonged to the old folder.`);
  } catch (e) {
    appendSystemMsg(`◆ Could not reach the proxy: ${e.message}`);
  }
}

async function cmdBackend(args) {
  const want = (args || '').trim().toLowerCase();

  if (!want) {
    try {
      const res = await fetch('/api/backend', { cache: 'no-store' });
      const d = await res.json();
      let msg = `◆ Backend: ${d.backend}\n◆ Available: ${d.available.join(', ')}`;
      if (d.backend === 'claude') {
        msg += `\n◆ Working directory: ${d.cwd}\n◆ Permissions: ${d.permissionMode}`;
      }
      appendSystemMsg(msg);
    } catch (e) {
      appendSystemMsg(`◆ Could not read backend: ${e.message}`);
    }
    return;
  }

  try {
    const res = await fetch('/api/backend', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ backend: want }),
    });
    const d = await res.json();
    if (!res.ok || !d.ok) {
      appendSystemMsg(`◆ ${d.detail || 'Switch failed.'}`);
      return;
    }
    const previous = activeBackend;
    // Each backend remembers its own model. Without this, a round trip
    // through claude and back overwrote whatever the user had picked with
    // /model — a feature that is supposed to leave the Hermes side alone
    // quietly discarding a Hermes setting.
    rememberModel(previous, cfg.model);
    abortStream();
    saveHistory(previous);          // this conversation belongs to the old agent
    activeBackend = d.backend;
    cfg.model = recallModel(d.backend) || d.model;
    saveConfig();
    applyModelContext(cfg.model);   // claude-code and a local model differ by ~2x
    // The two backends keep separate transcripts — the CLI has its own session
    // on disk. Carrying this window's history across would narrate one agent's
    // replies to the other as if it had said them, so the window swaps to the
    // conversation that belongs to the agent now answering rather than binning
    // both of them.
    history = loadHistory();
    lastTokens = { prompt: 0, completion: 0, total: 0 };
    updateContextUI();
    showTranscript();
    syncCommandHint();  // which commands exist just changed
    // The header quick switcher is direct-only — arriving on direct shows it,
    // leaving direct hides it (and closes its menu if one was open).
    updateQuickSwitch();
    // A backend may be bound to its own character. resolveCharacter keeps an
    // explicit /character pick, so this only moves when nothing was pinned.
    if (characterManifest) applyCharacter(resolveCharacter());
    appendSystemMsg(`◆ Backend: ${previous} → ${d.backend}`);
    if (d.backend === 'claude') {
      appendSystemMsg(`◆ Working in ${d.cwd} (${d.permissionMode}).`);
    }
  } catch (e) {
    appendSystemMsg(`◆ Could not switch backend: ${e.message}`);
  }
}

// Profiles are separate Hermes homes on separate ports, so this is the one
// switch that changes the personality, the model list and the key at once. The
// transcript is *not* per profile: /new is there for anyone who wants a clean
// one, and silently binning a conversation is worse than carrying it over.
async function cmdProfile(args) {
  const want = (args || '').trim();

  if (!want) {
    try {
      const res = await fetch('/api/profile', { cache: 'no-store' });
      const d = await res.json();
      let msg = `◆ Profile: ${d.profile}\n◆ Available: ${d.available.join(', ')}`
              + `\n◆ Upstream: ${d.upstream}${d.upstreamOk ? '' : ` — ${d.detail}`}`;
      if (d.pinned) msg += '\n◆ HERMES_API_URL is pinned, so switching will not move the port.';
      appendSystemMsg(msg);
    } catch (e) {
      appendSystemMsg(`◆ Could not read profile: ${e.message}`);
    }
    return;
  }

  try {
    const res = await fetch('/api/profile', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ profile: want }),
    });
    const d = await res.json();
    if (!res.ok || !d.ok) {
      appendSystemMsg(`◆ ${d.detail || 'Switch failed.'}`
        + (d.available ? `\n◆ Available: ${d.available.join(', ')}` : ''));
      return;
    }
    const previous = activeProfile;
    abortStream();
    // Model choice is per profile for the same reason it is per backend: each
    // one serves its own ids, and the old pick means nothing to the new one.
    rememberModel(`hermes:${previous}`, cfg.model);
    activeProfile = d.profile;
    availableModels = [];
    cfg.model = recallModel(`hermes:${d.profile}`);
    await hydrateFromProxy();   // fills cfg.model from the new upstream if blank
    saveConfig();
    syncNameChrome();
    if (characterManifest) applyCharacter(resolveCharacter());
    appendSystemMsg(`◆ Profile: ${previous} → ${d.profile} (${d.upstream})`);
    if (!d.upstreamOk) {
      appendSystemMsg(`◆ Nothing is answering on ${d.upstream} yet: ${d.detail}`
        + `\n◆ Start it with: hermes -p ${d.profile} gateway run`);
    }
  } catch (e) {
    appendSystemMsg(`◆ Could not switch profile: ${e.message}`);
  }
}

function appendSystemMsg(text) {
  const div = document.createElement('div');
  div.className = 'msg system';
  div.innerHTML = `
    <div class="msg-body" style="color: var(--text-cyan); white-space: pre-line;">${escHtml(text)}</div>
  `;
  $('messages').appendChild(div);
  scrollBottom();
}

// The failure half of a system line — same ◆ voice, but the err class turns
// the cyan border red. The quick switcher's refused saves word themselves
// this way; no inline color here, or it would beat the class.
function appendSystemErr(text) {
  const div = document.createElement('div');
  div.className = 'msg system err';
  div.innerHTML = `
    <div class="msg-body" style="white-space: pre-line;">${escHtml(text)}</div>
  `;
  $('messages').appendChild(div);
  scrollBottom();
}

async function handleSlashCommand(input) {
  const trimmed = input.trim();
  const parts = trimmed.split(/\s+/);
  const name = parts[0].slice(1).toLowerCase();  // drop the leading '/'
  const args = parts.slice(1).join(' ');

  const cmd = COMMAND_NAMES.get(name);
  // Unhandled slashes are not an error — they fall through to the backend,
  // which is how Claude Code's own commands (/compact, /cost) keep working.
  if (!cmd) return false;

  // Commands are not blocked while she is answering. Blocking them shut the
  // chat-window route to /backend at exactly the moment someone wants it —
  // mid-reply — which is what the whole lifecycle fix was for. The ones that
  // disturb a live reply cancel it first (see cmdClear); the rest are reads.
  if (!commandAvailable(cmd)) {
    appendSystemMsg(`◆ /${cmd.name} is not available on the ${activeBackend} backend.`);
    return true;
  }

  await cmd.run(args);
  return true;
}

// ── Init ──────────────────────────────────────────────────────────────────────

function syncNameChrome() {
  syncCommandHint();  // backend-dependent, so it rides the same refresh
  const name = displayName();
  if ($('display-name')) $('display-name').textContent = name;
  if ($('portrait-label')) $('portrait-label').textContent = name;
  const welcomeName = document.querySelector('#welcome .welcome-name');
  if (welcomeName) welcomeName.textContent = name;
}

async function hydrateFromProxy() {
  try {
    const res = await fetch('/api/skin-config', { cache: 'no-store' });
    if (!res.ok) return;
    const data = await res.json();
    let changed = false;

    // Capture profile name
    if (data.profile) {
      activeProfile = data.profile;
      changed = true;
    }

    // Which agent is answering. Drives /help's visible command set, so it has
    // to be read before the first command can be dispatched.
    if (data.backend) activeBackend = data.backend;

    // Capture available models for the dropdown
    mergeModels(data.availableModels);

    if (data.endpoint && (!cfg.endpoint || cfg.endpoint === 'http://127.0.0.1:8642/v1')) {
      cfg.endpoint = data.endpoint;
      changed = true;
    }
    if (data.model && !cfg.model) {
      cfg.model = data.model;
      changed = true;
    }
    if (changed) saveConfig();
    // Resolved per model, so data.contextLength is only the last-resort answer
    // this call already folds in.
    await applyModelContext(cfg.model);
    // The skin-config path is also where backend changes land at load/refresh
    // time — the quick switcher's visibility follows it.
    updateQuickSwitch();
  } catch {
    // static file server without proxy — user may set key/endpoint manually
  }
}

// Probes the *configured* endpoint, not the proxy's own upstream — a bad
// endpoint in CONFIGURATION must read as NO LINK, not borrow the proxy's health.
async function probeLink() {
  setStatus('LINKING', 'busy');
  const r = await checkEndpoint();
  if (r.ok) mergeModels(r.models);
  setStatus(r.ok ? 'LINKED' : 'NO LINK', r.ok ? 'ready' : 'error');
  if ($('endpoint-hint')) {
    $('endpoint-hint').textContent = r.ok
      ? `ENDPOINT: ${cfg.endpoint} · ${r.detail}`
      : `ENDPOINT ERROR: ${r.detail}`;
  }
}

// ── Proactive push ────────────────────────────────────────────────────────────
// serve.py's /api/push is an SSE fan-out: anything that can reach the proxy —
// a Hermes hook, a cron job, a bare curl — POSTs a message and it lands here as
// if the agent spoke first.
//
//   curl -X POST localhost:8766/api/push -d '{"text":"tests are green"}'

// Deliver one, however it got here.
window.hermesPush = function (text) {
  if (!text) return;
  $('welcome')?.remove();
  appendMessage('assistant', text);
  history.push({ role: 'assistant', content: text });
  saveHistory();
  setPortraitExpression(detectExpression(text));
  setTimeout(() => setPortraitExpression('neutral'), 2500);
};

// Browser mode only. In the widget the *host* holds this stream and calls
// hermesPush() directly, because WebKit suspends an idle page whose window has
// never been shown — which is exactly the state an unprompted message has to
// interrupt. See PushClient.swift.
function subscribePush() {
  const es = new EventSource('/api/push');
  es.addEventListener('push', e => {
    try { window.hermesPush(JSON.parse(e.data).text || ''); } catch { /* not ours */ }
  });
  return es;
}

document.addEventListener('DOMContentLoaded', async () => {
  if (WIDGET) document.body.classList.add('widget');

  if (PORTRAIT_TOGGLE) {
    document.body.classList.add('portrait-toggle');
    let open = false;
    try { open = localStorage.getItem('portraitOpen') === '1'; } catch { /* private mode */ }
    setPortraitOpen(open);
    document.getElementById('portrait-toggle')
      ?.addEventListener('click', () => setPortraitOpen(true));
    document.getElementById('portrait-frame')
      ?.addEventListener('click', () => setPortraitOpen(false));
  }

  syncNameChrome();
  updateContextUI();
  setPortraitExpression('neutral');
  if (!WIDGET) subscribePush();

  await hydrateFromProxy();
  await loadCustomCommands();
  syncNameChrome();
  updateContextUI();
  // After hydrate: the transcript is stored per backend and the manifest can
  // bind a character to the detected profile or backend, and none of those are
  // known until the proxy has answered.
  history = loadHistory();
  if (history.length) {
    try { lastTokens = { ...lastTokens, ...JSON.parse(
      localStorage.getItem(`${historyKey()}-tokens`) || '{}') }; } catch { /* meter starts at 0 */ }
    showTranscript();
    updateContextUI();
  }
  await loadCharacters();

  if ($('endpoint-hint')) $('endpoint-hint').textContent = `ENDPOINT: ${cfg.endpoint}`;
  probeLink();

  // First-run wizard
  if (checkFirstRun()) {
    await runFirstRunWizard();
  }

  // Settings handlers
  $('settings-btn').addEventListener('click', openSettings);
  $('close-settings').addEventListener('click', closeSettings);
  $('overlay').addEventListener('click', closeSettings);
  $('save-settings').addEventListener('click', applySettings);
  $('test-settings').addEventListener('click', testSettings);
  // Provider cards, key probe, voice PREVIEW — all no-ops without the Task 5
  // markup, so an older cached index.html still gets a working old panel.
  wireProviderPanel();
  // Header quick switcher — same guard: no Task 8 markup, nothing to wire.
  wireQuickSwitch();
  $('reset-settings').addEventListener('click', () => {
    if (confirm('Reset all configuration to defaults?')) {
      cfg = { ...DEFAULTS };
      localStorage.removeItem('hermes-firstrun');
      saveConfig();
      syncNameChrome();
      updateContextUI();
      openSettings();
      setSettingsStatus('RESET TO DEFAULTS — TEST, THEN SAVE.', null);
    }
  });

  document.addEventListener('keydown', e => {
    if (e.key !== 'Escape') return;
    if (quickSwitchIsOpen()) quickSwitchClose();
    else if (!$('settings-panel').classList.contains('hidden')) closeSettings();
    else if (streaming) abortStream();   // the keyboard half of the STOP button
  });

  // Model select → text input sync
  const modelSelect = $('cfg-model-select');
  if (modelSelect) {
    modelSelect.addEventListener('change', async () => {
      $('cfg-model').value = modelSelect.value;
      // Show the window that model will actually be measured against, so the
      // field is a confirmation rather than something to look up.
      $('cfg-context').value = await contextFor(modelSelect.value);
    });
  }

  // Clear button. No longer refused mid-stream — cmdClear cancels the reply
  // first, and being unable to clear was only ever a symptom of having no way
  // to stop one.
  $('clear-btn').addEventListener('click', cmdClear);

  // Input form — intercept slash commands
  $('input-form').addEventListener('submit', async e => {
    e.preventDefault();
    // Checked before the empty-text guard: while streaming the button is STOP
    // and the box is disabled, so there is never any text to submit with it.
    if (streaming) { abortStream(); return; }
    const text = $('input').value.trim();
    if (!text) return;

    // Awaited so this handler finishes its own command before returning.
    // It does not serialise across submissions — two fast Enter presses are
    // two dispatches and can still overlap. Worth real sequencing only if a
    // command turns up where overlapping actually corrupts something.
    if (text.startsWith('/')) {
      $('input').value = '';
      autoResize($('input'));
      if (await handleSlashCommand(text)) return;
      // Not one of ours — hand it to the backend as typed.
      send(text);
      return;
    }

    $('input').value = '';
    autoResize($('input'));
    send(text);
  });

  $('input').addEventListener('keydown', e => {
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault();
      $('input-form').requestSubmit();
    }
  });

  $('input').addEventListener('input', () => autoResize($('input')));
  $('input').focus();
});
