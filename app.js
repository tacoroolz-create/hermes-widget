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
let firstRunComplete = false;         // set true after wizard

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

let cfg = loadConfig();
let history = [];
let streaming = false;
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

  const el = document.getElementById('portrait-sprite');
  if (!el) return;

  // Always re-apply portrait expression + react bounce
  el.classList.remove(...ALL_EXPR_CLASSES);
  el.classList.add(EMOTION_TO_SPRITE[mapped] || 'expr-neutral');

  // Update full-body sprite — only swap class when expression changes
  // (one-shot animations play once per expression change, not every chunk)
  const body = document.getElementById('body-sprite');
  if (body && mapped !== prevExpression) {
    body.classList.remove(...ALL_BODY_CLASSES);
    void body.offsetWidth;  // force reflow so one-shot animation restarts
    body.classList.add(EMOTION_TO_BODY[mapped] || 'body-neutral');
  }

  // Bounce/reaction animation on every trigger
  if (reactTimeout) clearTimeout(reactTimeout);
  el.classList.remove('reacting');
  // force reflow so animation restarts
  void el.offsetWidth;
  el.classList.add('reacting');
  reactTimeout = setTimeout(() => el.classList.remove('reacting'), 320);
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
  const label = role === 'user' ? 'YOU' : cfg.name;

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
    const res = await fetch(`${apiBase()}/chat/completions`, {
      method: 'POST', headers, body: JSON.stringify(body),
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

  } catch (err) {
    bodyEl.closest('.msg')?.remove();
    history.pop();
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
  // Keep current selection
  const current = sel.value || cfg.model || '';
  sel.innerHTML = '<option value="">— Select Model —</option>';
  // Add hermes-agent first (the default)
  const allModels = ['hermes-agent', ...availableModels.filter(m => m !== 'hermes-agent')];
  for (const m of allModels) {
    const opt = document.createElement('option');
    opt.value = m;
    opt.textContent = m;
    sel.appendChild(opt);
  }
  // Restore selection
  if (current) sel.value = current;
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
  // Sync select with text input
  const sel = $('cfg-model-select');
  if (sel && cfg.model) sel.value = cfg.model;
  $('settings-panel').classList.remove('hidden');
  $('overlay').classList.remove('hidden');
}

function closeSettings() {
  $('settings-panel').classList.add('hidden');
  $('overlay').classList.add('hidden');
}

function applySettings() {
  // Model: prefer select, fall back to text input
  const sel = $('cfg-model-select');
  const selVal = sel ? sel.value.trim() : '';
  const txtVal = $('cfg-model').value.trim();
  cfg.model      = selVal || txtVal || DEFAULTS.model;

  cfg.name       = $('cfg-name').value.trim();  // blank = profile name
  cfg.endpoint   = $('cfg-endpoint').value.trim() || DEFAULTS.endpoint;
  cfg.key        = $('cfg-key').value.trim();
  cfg.system     = $('cfg-system').value.trim();
  cfg.maxTokens  = parseInt($('cfg-maxtokens').value) || 0;
  cfg.contextLength = parseInt($('cfg-context').value) || DEFAULTS.contextLength;
  cfg.activity   = $('cfg-activity').checked;
  cfg.timestamps = $('cfg-timestamps').checked;

  // Sync the text input with the select
  if (sel && cfg.model) {
    $('cfg-model').value = cfg.model;
  }

  firstRunComplete = true;
  localStorage.setItem('hermes-firstrun', '1');

  saveConfig();
  syncNameChrome();
  updateContextUI();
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
  const stored = localStorage.getItem('hermes-firstrun');
  if (stored === '1') {
    firstRunComplete = true;
    return false;
  }
  // Check if we have enough config already (endpoint + proxy has key)
  // If proxy is up and has auth, we can auto-complete the wizard
  return true;
}

async function runFirstRunWizard() {
  // Try to auto-detect everything from the proxy
  const profileName = activeProfile || 'HERMES';
  const name = cfg.name || profileName;

  // Show a welcome message
  const welcomeDiv = document.querySelector('#welcome');
  if (welcomeDiv) {
    welcomeDiv.innerHTML = `
      <p class="welcome-name">${escHtml(name)}</p>
      <p class="ready-text">First-time setup detected.<br>
      Profile: <strong>${escHtml(activeProfile)}</strong><br>
      Endpoint: <strong>${escHtml(cfg.endpoint)}</strong><br>
      Model: <strong>${escHtml(cfg.model)}</strong><br>
      Context: <strong>${cfg.contextLength.toLocaleString()}</strong> tokens<br><br>
      Opening configuration...<span class="blink">…</span></p>
    `;
  }

  // If proxy has auth and models, auto-save and just inform
  try {
    const health = await fetch('/api/health', { cache: 'no-store' });
    const healthData = health.ok ? await health.json() : null;

    if (healthData && healthData.ok && healthData.proxyAuth) {
      // Everything is auto-detected — just mark first run as done
      firstRunComplete = true;
      localStorage.setItem('hermes-firstrun', '1');
      if (welcomeDiv) {
        welcomeDiv.innerHTML = `
          <p class="welcome-name">${escHtml(name)}</p>
          <p class="ready-text">Configuration auto-detected!<br>
          Profile: <strong>${escHtml(activeProfile)}</strong> · Linked & ready.<br>
          Awaiting your command<span class="blink">…</span></p>
          <p class="endpoint-hint">ENDPOINT: ${escHtml(cfg.endpoint)} · UPSTREAM OK</p>
        `;
      }
      return;
    }
  } catch {}

  // If we get here, open the settings panel for manual config
  openSettings();
  // Add a helpful note
  const body = document.querySelector('.settings-body');
  if (body) {
    const note = document.createElement('div');
    note.className = 'setting-group';
    note.style.color = 'var(--text-cyan)';
    note.style.fontSize = '8px';
    note.style.lineHeight = '1.8';
    note.innerHTML = '★ First-time setup: Detected profile <strong>' + escHtml(activeProfile) + '</strong>. Adjust settings below, then SAVE to begin.';
    body.insertBefore(note, body.firstChild);
  }
}

// ── Slash commands ────────────────────────────────────────────────────────────

const SLASH_COMMANDS = {
  '/new': {
    desc: 'Clear conversation and start fresh',
    handler: cmdClear,
  },
  '/model': {
    desc: 'Show or change the current model',
    handler: cmdModel,
  },
  '/learn': {
    desc: 'Load a skill into the agent session',
    handler: cmdLearn,
  },
};

function cmdClear() {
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
  const name = cfg.name || activeProfile || 'HERMES';
  welcome.innerHTML = `
    <p class="welcome-name">${escHtml(name)}</p>
    <p class="ready-text">Session cleared.<br>Awaiting your command<span class="blink">…</span></p>
    <p class="endpoint-hint">ENDPOINT: ${escHtml(cfg.endpoint)}</p>
  `;
  $('messages').appendChild(welcome);
  appendSystemMsg('◆ Session cleared.');
}

function cmdModel(args) {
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
  appendSystemMsg(`◆ Model switched: ${oldModel} → ${newModel}`);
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

function appendSystemMsg(text) {
  const div = document.createElement('div');
  div.className = 'msg system';
  div.innerHTML = `
    <div class="msg-body" style="color: var(--text-cyan); white-space: pre-line;">${escHtml(text)}</div>
  `;
  $('messages').appendChild(div);
  scrollBottom();
}

function handleSlashCommand(input) {
  const trimmed = input.trim();
  const parts = trimmed.split(/\s+/);
  const cmd = parts[0].toLowerCase();
  const args = parts.slice(1).join(' ');

  // Check for partial matches (/mod, /ne, /lea etc.)
  const matched = Object.keys(SLASH_COMMANDS).find(c => c.startsWith(cmd) && cmd.length >= 2);
  if (!matched) return false;

  const command = SLASH_COMMANDS[matched];
  command.handler(args);
  return true;
}

// ── Init ──────────────────────────────────────────────────────────────────────

function syncNameChrome() {
  const name = cfg.name || activeProfile || 'HERMES';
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

    // Capture available models for the dropdown
    if (data.availableModels && data.availableModels.length > 0) {
      availableModels = data.availableModels;
    }

    if (data.endpoint && (!cfg.endpoint || cfg.endpoint === 'http://127.0.0.1:8642/v1')) {
      cfg.endpoint = data.endpoint;
      changed = true;
    }
    if (data.model && !cfg.model) {
      cfg.model = data.model;
      changed = true;
    }
    if (data.contextLength && (!cfg.contextLength || cfg.contextLength === DEFAULTS.contextLength)) {
      cfg.contextLength = data.contextLength;
      changed = true;
    }
    if (changed) saveConfig();
  } catch {
    // static file server without proxy — user may set key/endpoint manually
  }
}

async function probeLink() {
  setStatus('LINKING', 'busy');
  try {
    // Prefer proxy health
    const health = await fetch('/api/health', { cache: 'no-store' }).catch(() => null);
    if (health && health.ok) {
      const data = await health.json();
      if (data.ok) {
        setStatus('LINKED', 'ready');
        if ($('endpoint-hint')) {
          $('endpoint-hint').textContent = `ENDPOINT: ${cfg.endpoint}  ·  UPSTREAM OK`;
        }
        return;
      }
      setStatus('NO LINK', 'error');
      if ($('endpoint-hint')) {
        $('endpoint-hint').textContent = `ENDPOINT ERROR: ${data.detail || 'upstream down'}`;
      }
      return;
    }

    // Fallback: direct models check
    const headers = {};
    if (cfg.key) headers['Authorization'] = `Bearer ${cfg.key}`;
    const res = await fetch(`${apiBase()}/models`, { headers, cache: 'no-store' });
    if (res.ok) {
      setStatus('LINKED', 'ready');
      if ($('endpoint-hint')) $('endpoint-hint').textContent = `ENDPOINT: ${cfg.endpoint}`;
    } else {
      setStatus('NO LINK', 'error');
      const err = await res.text().catch(() => res.statusText);
      if ($('endpoint-hint')) {
        $('endpoint-hint').textContent = `ENDPOINT ERROR HTTP ${res.status}: ${err.slice(0, 120)}`;
      }
    }
  } catch (e) {
    setStatus('NO LINK', 'error');
    if ($('endpoint-hint')) {
      $('endpoint-hint').textContent =
        `NO LINK — run: python3 serve.py   (${e.message})`;
    }
  }
}

document.addEventListener('DOMContentLoaded', async () => {
  syncNameChrome();
  updateContextUI();
  setPortraitExpression('neutral');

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
  $('reset-settings').addEventListener('click', () => {
    if (confirm('Reset all configuration to defaults?')) {
      cfg = { ...DEFAULTS };
      firstRunComplete = false;
      localStorage.removeItem('hermes-firstrun');
      saveConfig();
      syncNameChrome();
      updateContextUI();
      openSettings();
    }
  });

  // Model select → text input sync
  const modelSelect = $('cfg-model-select');
  if (modelSelect) {
    modelSelect.addEventListener('change', () => {
      $('cfg-model').value = modelSelect.value;
    });
  }

  // Clear button
  $('clear-btn').addEventListener('click', () => {
    if (streaming) return;
    cmdClear();
  });

  // Input form — intercept slash commands
  $('input-form').addEventListener('submit', e => {
    e.preventDefault();
    const text = $('input').value.trim();
    if (!text) return;

    // Check for slash commands first
    if (text.startsWith('/') && handleSlashCommand(text)) {
      $('input').value = '';
      autoResize($('input'));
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
