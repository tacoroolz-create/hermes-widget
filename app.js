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
};

let activeProfile = 'default';       // detected from serve.py
let availableModels = [];             // detected from serve.py
let activeBackend = 'hermes';         // detected from serve.py; hermes is the default

// Single source of truth for the agent's shown name — cfg override, else the
// profile detected by serve.py, else the fallback.
// 'default' is the profile *fallback*, not a name anyone wants on screen.
const displayName = () =>
  cfg.name || (activeProfile === 'default' ? '' : activeProfile) || 'HERMES';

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

let currentExpression = '';
let reactTimeout = null;

function setPortraitExpression(expr) {
  // Map unknown expressions to neutral
  const mapped = EMOTION_TO_SPRITE[expr] ? expr : 'neutral';

  // Track whether the expression actually changed
  const prevExpression = currentExpression;
  currentExpression = mapped;

  // The native sprite is the widget's body sprite — it only needs the changes,
  // since Core Animation plays each one-shot once per expression, same as CSS.
  if (mapped !== prevExpression) toSprite({ expr: mapped });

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

function ensureSessionId() {
  if (!sessionId) {
    sessionId = `skin-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
    localStorage.setItem('hermes-session-id', sessionId);
  }
  return sessionId;
}

// ── Markdown (minimal) ────────────────────────────────────────────────────────

function renderMarkdown(text) {
  const blocks = [];
  text = text.replace(/```([\w]*)\n?([\s\S]*?)```/g, (_, lang, code) => {
    const i = blocks.length;
    blocks.push(`<pre><code>${escHtml(code.trim())}</code></pre>`);
    return `\x00BLOCK${i}\x00`;
  });

  text = text.replace(/`([^`]+)`/g, (_, c) => `<code>${escHtml(c)}</code>`);
  text = text.replace(/^### (.+)$/gm, '<h3>$1</h3>');
  text = text.replace(/^## (.+)$/gm,  '<h2>$1</h2>');
  text = text.replace(/^# (.+)$/gm,   '<h1>$1</h1>');
  text = text.replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>');
  text = text.replace(/\*(.+?)\*/g,     '<em>$1</em>');
  text = text.replace(/^---+$/gm, '<hr>');
  text = text.replace(/^> (.+)$/gm, '<blockquote>$1</blockquote>');
  text = text.replace(/\[([^\]]+)\]\(([^)]+)\)/g,
    '<a href="$2" target="_blank" rel="noopener">$1</a>');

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

function escHtml(s) {
  return s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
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

function setInputDisabled(v) {
  $('input').disabled = v;
  $('send-btn').disabled = v;
  streaming = v;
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
  if (cfg.system) msgs.push({ role: 'system', content: cfg.system });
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

  history.push({ role: 'user', content: userText });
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

  if (cfg.maxTokens > 0) body.max_tokens = cfg.maxTokens;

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
      const err = await res.text().catch(() => res.statusText);
      throw new Error(`HTTP ${res.status}: ${err}`);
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
          bodyEl.innerHTML = renderMarkdown(fullContent);
          bodyEl.classList.add('stream-cursor');
          scrollBottom();
          setPortraitExpression(detectExpression(fullContent));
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

    bodyEl.classList.remove('stream-cursor');
    setActivity(null);
    history.push({ role: 'assistant', content: fullContent || '(no content)' });
    setStatus('READY', 'ready');
    setTimeout(() => setPortraitExpression('neutral'), 2500);
    // The host decides whether this warrants a bubble — it knows whether the
    // chat window is on screen right now and this page does not.
    toSprite({ event: 'reply', text: fullContent });

  } catch (err) {
    bodyEl.closest('.msg')?.remove();
    history.pop();
    // An abort is the user cancelling — clearing, or switching backends. That
    // is not an error and should not put her in a sad face about it.
    if (err.name === 'AbortError') {
      setActivity(null);
      setStatus('STANDBY', 'ready');
      setStreaming(false);
      setInputDisabled(false);
      return;
    }
    appendError(err.message);
    setActivity(null);
    setStatus('ERROR', 'error');
    setPortraitExpression('sad');
    setTimeout(() => setPortraitExpression('neutral'), 3000);
  } finally {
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
  populateModelSelect();
  setSettingsStatus('');
  $('settings-panel').classList.remove('hidden');
  $('overlay').classList.remove('hidden');
  $('cfg-name').focus();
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

function applySettings() {
  cfg = { ...cfg, ...readSettingsForm() };
  // Reflect normalization back into the form so what you see is what was saved.
  $('cfg-endpoint').value = cfg.endpoint;
  $('cfg-model').value    = cfg.model;

  localStorage.setItem('hermes-firstrun', '1');
  saveConfig();
  syncNameChrome();
  // A number typed here belongs to the model it was typed for; an emptied field
  // is how you throw an override away and go back to what the provider says.
  const override = $('cfg-context').value.trim() ? cfg.contextLength : 0;
  if (!override) rememberContext(cfg.model, 0);
  applyModelContext(cfg.model, override);
  closeSettings();
  probeLink();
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
    name: 'backend',
    aliases: [],
    usage: '/backend [hermes|claude]',
    desc: 'Show or switch which agent answers',
    run: cmdBackend,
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

// name/alias → definition. Built once; every command resolves through it.
const COMMAND_NAMES = new Map();
for (const cmd of COMMANDS) {
  for (const n of [cmd.name, ...cmd.aliases]) COMMAND_NAMES.set(n, cmd);
}

function commandAvailable(cmd) {
  return !cmd.backends || cmd.backends.includes(activeBackend);
}

function cmdClear() {
  // Cancel anything still streaming before emptying the page under it.
  // Without this the in-flight reply keeps writing into a detached node and
  // then pushes its turn onto a history that was just cleared.
  if (inflight) { inflight.abort(); inflight = null; }
  history = [];
  lastTokens = { prompt: 0, completion: 0, total: 0 };
  sessionId = '';
  localStorage.removeItem('hermes-session-id');
  updateContextUI();
  $('messages').innerHTML = '';
  setPortraitExpression('neutral');
  setStatus('STANDBY', 'ready');
  const welcome = document.createElement('div');
  welcome.id = 'welcome';
  welcome.innerHTML = `
    <p class="welcome-name">${escHtml(displayName())}</p>
    <p class="ready-text">Session cleared.<br>Awaiting your command<span class="blink">…</span></p>
    <p class="endpoint-hint">ENDPOINT: ${escHtml(cfg.endpoint)}</p>
  `;
  $('messages').appendChild(welcome);
  appendSystemMsg('◆ Session cleared.');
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
    activeBackend = d.backend;
    cfg.model = recallModel(d.backend) || d.model;
    saveConfig();
    applyModelContext(cfg.model);   // claude-code and a local model differ by ~2x
    // The two backends keep separate transcripts — the CLI has its own session
    // on disk. Carrying this window's history across would narrate one agent's
    // replies to the other as if it had said them.
    cmdClear();
    syncCommandHint();  // which commands exist just changed
    appendSystemMsg(`◆ Backend: ${previous} → ${d.backend}`);
    if (d.backend === 'claude') {
      appendSystemMsg(`◆ Working in ${d.cwd} (${d.permissionMode}).`);
    }
  } catch (e) {
    appendSystemMsg(`◆ Could not switch backend: ${e.message}`);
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
  // Update settings version text
  const ver = $('settings-version');
  if (ver) ver.textContent = `${name.toUpperCase()} FRONTEND · PS1 SKIN`;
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
  appendMessage('assistant', text);
  history.push({ role: 'assistant', content: text });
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

  syncNameChrome();
  updateContextUI();
  setPortraitExpression('neutral');
  if (!WIDGET) subscribePush();

  await hydrateFromProxy();
  syncNameChrome();
  updateContextUI();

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
    if (e.key === 'Escape' && !$('settings-panel').classList.contains('hidden')) {
      closeSettings();
    }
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

  // Clear button
  $('clear-btn').addEventListener('click', () => {
    if (streaming) return;
    cmdClear();
  });

  // Input form — intercept slash commands
  $('input-form').addEventListener('submit', async e => {
    e.preventDefault();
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
