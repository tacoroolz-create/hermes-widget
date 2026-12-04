const fs = require('fs');
const vm = require('vm');

// Exercise the real player JavaScript with a fake SDK, not a syntax-only check.
// No token is printed or persisted; the fake proves first-token and refresh flow.
const elements = {
  status: { textContent: '' },
  enable: { disabled: true, listener: null, addEventListener(name, cb) { this.listener = cb; } },
};
const events = [];
const sandbox = {
  console,
  document: { getElementById: id => elements[id] },
};
sandbox.window = sandbox;
sandbox.window.webkit = { messageHandlers: { spotifyPlayer: { postMessage: e => events.push(e) } } };
sandbox.Spotify = { Player: function (options) {
  this.options = options;
  this.listeners = {};
  this.connected = false;
  this.addListener = (name, cb) => { this.listeners[name] = cb; };
  this.connect = () => {
    this.connected = true;
    options.getOAuthToken(token => { this.initialToken = token; });
    sandbox.fakePlayer = this;
    return Promise.resolve(true);
  };
  this.disconnect = () => { this.connected = false; };
  this.activateElement = () => { this.activated = true; };
  this.operations = [];
  this.pause = async () => { this.operations.push('pause'); };
  this.resume = async () => { this.operations.push('resume'); };
  this.nextTrack = async () => { this.operations.push('next'); };
  this.previousTrack = async () => { this.operations.push('previous'); };
  this.setVolume = async value => { this.operations.push('volume:' + value); };
} };
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync('spotify_player.js', 'utf8'), sandbox, { filename: 'spotify_player.js' });
sandbox.startVeraPlayer('initial-secret');

const assert = (condition, message) => { if (!condition) throw new Error(message); };
assert(sandbox.fakePlayer.connected, 'player did not connect');
assert(sandbox.fakePlayer.initialToken === 'initial-secret', 'initial token did not reach SDK');
sandbox.fakePlayer.listeners.ready({ device_id: 'vera-device' });
assert(events.some(e => e.event === 'ready' && e.device_id === 'vera-device'), 'ready did not reach Swift');
assert(!elements.enable.disabled, 'audio button did not enable');

// A later token request must cross the native bridge instead of reusing the
// consumed initial token. The native reply resolves the SDK's callback.
let refreshed = '';
sandbox.fakePlayer.options.getOAuthToken(token => { refreshed = token; });
assert(events.some(e => e.event === 'token'), 'refresh did not request a native token');
sandbox.receiveSpotifyToken('refreshed-secret');
assert(refreshed === 'refreshed-secret', 'refreshed token did not reach SDK');

elements.enable.listener();
assert(sandbox.fakePlayer.activated, 'audio gesture did not activate SDK');
assert(events.some(e => e.event === 'activated'), 'audio gesture did not reach Swift');
sandbox.fakePlayer.listeners.player_state_changed({ paused: false, track_window: { current_track: { name: 'Song' } } });
assert(events.some(e => e.event === 'state' && e.paused === false), 'playback state did not reach Swift');

(async () => {
  await sandbox.veraPlayerCommand('pause');
  const skipping = sandbox.veraPlayerCommand('next');
  const resuming = sandbox.veraPlayerCommand('resume');
  await Promise.all([skipping, resuming]);
  await sandbox.veraPlayerCommand('previous');
  await sandbox.veraPlayerCommand('volume', 0.4);
  await sandbox.veraPlayerCommand('volume', 9);  // clamped by the JS boundary
  const operations = sandbox.fakePlayer.operations;
  assert(operations[0] === 'pause', 'pause did not reach SDK');
  assert(operations[1] === 'next' && operations[2] === 'resume', 'resume overtook skip');
  assert(operations.includes('previous'), 'previous did not reach SDK');
  assert(operations.includes('volume:0.4') && operations.includes('volume:1'), 'volume was not applied/clamped');
  console.log('ok — player JS token/refresh, ready/state, serialized pause/skip/resume, previous, volume');
})().catch(error => { console.error(error); process.exit(1); });
