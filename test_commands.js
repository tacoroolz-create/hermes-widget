/**
 * Checks on the slash command table.
 *
 * app.js is browser code, so it runs here inside a vm with just enough DOM
 * stubbed to reach the command definitions. That keeps the table honest
 * without dragging in a test framework or a headless browser.
 *
 *   node test_commands.js
 */

const fs = require('fs');
const vm = require('vm');

const noop = () => {};
const el = () => ({
  addEventListener: noop, appendChild: noop, focus: noop, classList: { add: noop, remove: noop },
  style: {}, value: '', textContent: '', innerHTML: '', querySelector: () => null,
});

const sandbox = {
  console,
  document: {
    getElementById: el, querySelector: () => null, querySelectorAll: () => [],
    createElement: el, addEventListener: noop, body: el(),
  },
  window: { matchMedia: () => ({ matches: false, addEventListener: noop }) },
  localStorage: { getItem: () => null, setItem: noop, removeItem: noop },
  fetch: () => Promise.reject(new Error('no network in tests')),
  navigator: { userAgent: 'node' },
  setTimeout, clearTimeout, setInterval, clearInterval,
  EventSource: function () { this.close = noop; this.addEventListener = noop; },
  URLSearchParams, URL, location: { search: '', href: 'http://127.0.0.1/' },
};
sandbox.globalThis = sandbox;

vm.createContext(sandbox);
vm.runInContext(fs.readFileSync('app.js', 'utf8'), sandbox, { filename: 'app.js' });

// Top-level const lives in the context's lexical scope rather than on the
// sandbox object, so reach it by evaluating in that same context.
const { COMMANDS, COMMAND_NAMES, renderMarkdown } = vm.runInContext(
  '({ COMMANDS, COMMAND_NAMES, renderMarkdown })', sandbox);
let failed = 0;
const check = (name, fn) => {
  try { fn(); console.log(`ok   ${name}`); }
  catch (e) { failed++; console.log(`FAIL ${name}: ${e.message}`); }
};
const assert = (cond, msg) => { if (!cond) throw new Error(msg); };

check('table is reachable and populated', () => {
  assert(COMMANDS && COMMANDS.length > 0, 'COMMANDS missing');
  // Built inside the vm, so it is that realm's Map — instanceof would fail
  // here for reasons that say nothing about the code. Check the shape instead.
  assert(typeof COMMAND_NAMES.get === 'function' && COMMAND_NAMES.size > 0,
         'COMMAND_NAMES is not a usable lookup');
});

check('every command is fully defined', () => {
  for (const c of COMMANDS) {
    for (const field of ['name', 'aliases', 'usage', 'desc', 'run']) {
      assert(c[field] !== undefined, `/${c.name} is missing ${field}`);
    }
    assert(typeof c.run === 'function', `/${c.name}.run is not a function`);
    assert(c.usage.startsWith(`/${c.name}`), `/${c.name} usage does not lead with its own name`);
  }
});

check('no name or alias is claimed twice', () => {
  // The whole point of the table: one string resolves to exactly one command.
  const seen = new Map();
  for (const c of COMMANDS) {
    for (const n of [c.name, ...c.aliases]) {
      assert(!seen.has(n), `"/${n}" is claimed by both /${seen.get(n)} and /${c.name}`);
      seen.set(n, c.name);
    }
  }
  assert(seen.size === COMMAND_NAMES.size, 'lookup map disagrees with the table');
});

check('lookup resolves names and aliases to one definition', () => {
  for (const c of COMMANDS) {
    for (const n of [c.name, ...c.aliases]) {
      assert(COMMAND_NAMES.get(n) === c, `"/${n}" does not resolve to /${c.name}`);
    }
  }
});

check('abbreviations no longer resolve', () => {
  // The old prefix matcher turned every prefix into a synonym. A definition
  // owns its names now, so a partial word is not one of them.
  assert(COMMAND_NAMES.get('ne') === undefined, '"/ne" still resolves');
  assert(COMMAND_NAMES.get('mod') === undefined, '"/mod" still resolves');
  assert(COMMAND_NAMES.get('lea') === undefined, '"/lea" still resolves');
});

check('backend-gated commands declare a real backend', () => {
  const known = ['hermes', 'claude'];
  for (const c of COMMANDS) {
    if (!c.backends) continue;
    assert(c.backends.length > 0, `/${c.name} has an empty backends list`);
    for (const b of c.backends) assert(known.includes(b), `/${c.name} names unknown backend ${b}`);
  }
});

check('core commands work on every backend', () => {
  for (const name of ['help', 'new', 'backend', 'remember', 'imagine']) {
    const c = COMMAND_NAMES.get(name);
    assert(c, `/${name} is missing`);
    assert(!c.backends, `/${name} must not be gated to one backend`);
  }
});

// ── Rendering ────────────────────────────────────────────────────────────────
//
// renderMarkdown's output goes straight into innerHTML, and its input is
// whatever the model said — which an agent that reads web pages, repos or email
// does not fully choose. These are the shapes that used to execute.

check('markup in a reply is escaped, not executed', () => {
  const out = renderMarkdown('<img src=x onerror="alert(1)">');
  assert(!out.includes('<img'), `raw tag survived: ${out}`);
  assert(out.includes('&lt;img'), `not escaped: ${out}`);
});

check('a script tag is inert', () => {
  const out = renderMarkdown('hi <script>fetch("/v1/chat/completions")</script>');
  assert(!/<script/i.test(out), `script tag survived: ${out}`);
});

check('a javascript: link leads nowhere', () => {
  const out = renderMarkdown('[click me](javascript:alert(1))');
  assert(!/href="javascript/i.test(out), `javascript: href survived: ${out}`);
  assert(out.includes('click me'), 'the label should still be readable');
});

check('a link cannot break out of its own attribute', () => {
  // The capture lands inside href="…"; an unescaped quote closed it and the
  // rest of the URL became attributes of the anchor.
  const out = renderMarkdown('[x](" onmouseover="alert(1))');
  assert(!/onmouseover=/.test(out), `attribute injected: ${out}`);
});

check('ordinary links and code still render', () => {
  const link = renderMarkdown('[docs](https://example.com/a?b=1&c=2)');
  assert(link.includes('href="https://example.com/a?b=1&amp;c=2"'), `link broke: ${link}`);
  const code = renderMarkdown('```\n<b>not bold</b>\n```');
  assert(code.includes('<pre><code>&lt;b&gt;'), `fence broke: ${code}`);
  assert(!code.includes('&amp;lt;'), `fence double-escaped: ${code}`);
  const quote = renderMarkdown('> quoted');
  assert(quote.includes('<blockquote>quoted</blockquote>'), `blockquote broke: ${quote}`);
});

check('/model refuses an id the server never listed', () => {
  const said = vm.runInContext(`
    availableModels = ['hermes-agent', 'hermes-agent-large'];
    cfg.model = 'hermes-agent';
    const said = [];
    appendSystemMsg = m => said.push(m);
    cmdModel('totally-fake-model');
    [cfg.model, said.join('')];
  `, sandbox);
  assert(said[0] === 'hermes-agent', `config took a fake model: ${said[0]}`);
  assert(/No such model/.test(said[1]), `no rejection message: ${said[1]}`);
});

check('/model still allows anything when no list was detected', () => {
  const model = vm.runInContext(`
    availableModels = [];
    cfg.model = 'hermes-agent';
    appendSystemMsg = () => {};
    applyModelContext = async () => {};
    saveConfig = () => {};
    cmdModel('some-local-gguf');
    cfg.model;
  `, sandbox);
  assert(model === 'some-local-gguf', `blocked with no list to check against: ${model}`);
});

console.log(failed ? `\n${failed} check(s) failed` : '\nall checks passed');
process.exit(failed ? 1 : 0);
