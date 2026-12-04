'use strict';

// Native bridge only. Tokens arrive through Swift and are never persisted here.
let veraPlayer = null;
let oauthCallback = null;
let initialOAuthToken = null;
let veraCommandQueue = Promise.resolve();

function playerPost(payload) {
  try { window.webkit.messageHandlers.spotifyPlayer.postMessage(payload); } catch (_) {}
}

function playerStatus(text) {
  document.getElementById('status').textContent = text;
}

window.veraPlayerError = function (message) {
  playerStatus(message);
  playerPost({ event: 'error', message });
};

window.receiveSpotifyToken = function (token) {
  if (!token) {
    window.veraPlayerError('Spotify token refresh failed. Log in again from Agent > Spotify Login.');
    return;
  }
  if (oauthCallback) {
    const callback = oauthCallback;
    oauthCallback = null;
    callback(token);
  }
};

window.startVeraPlayer = function (initialToken) {
  if (veraPlayer) {
    initialOAuthToken = initialToken;
    return;
  }
  if (!window.Spotify || !window.Spotify.Player) {
    window.veraPlayerError('The Spotify SDK did not load. Check the network and reload the player.');
    return;
  }

  playerPost({ event: 'connecting' });
  playerStatus('Connecting to Spotify…');
  initialOAuthToken = initialToken;
  veraPlayer = new Spotify.Player({
    name: 'Vera Agent',
    getOAuthToken: callback => {
      if (initialOAuthToken) {
        const token = initialOAuthToken;
        initialOAuthToken = null;
        callback(token);
      } else {
        oauthCallback = callback;
        playerPost({ event: 'token' });
      }
    },
    volume: 0.8,
  });

  veraPlayer.addListener('ready', ({ device_id }) => {
    playerStatus('Connected. Click ENABLE AUDIO once to allow playback.');
    document.getElementById('enable').disabled = false;
    playerPost({ event: 'ready', device_id });
  });
  veraPlayer.addListener('not_ready', () => {
    document.getElementById('enable').disabled = true;
    playerStatus('Vera’s player went offline.');
    playerPost({ event: 'not_ready' });
  });
  veraPlayer.addListener('player_state_changed', state => {
    if (!state) return;
    document.getElementById('enable').disabled = true;
    playerPost({
      event: 'state',
      paused: state.paused,
      track: state.track_window?.current_track?.name || '',
      artist: state.track_window?.current_track?.artists?.map(artist => artist.name).join(', ') || '',
    });
  });
  for (const name of ['initialization_error', 'authentication_error', 'account_error', 'playback_error']) {
    veraPlayer.addListener(name, ({ message }) => window.veraPlayerError(message));
  }
  veraPlayer.addListener('autoplay_failed', () => {
    playerStatus('Spotify blocked autoplay. Click ENABLE AUDIO to continue.');
    document.getElementById('enable').disabled = false;
  });

  // The first call uses initialOAuthToken; later refreshes use the native bridge.
  veraPlayer.connect();
};

// Every native transport action enters one promise queue. This prevents a
// resume requested after a skip from overtaking the SDK's nextTrack() call.
window.veraPlayerCommand = function (command, value) {
  veraCommandQueue = veraCommandQueue.then(async () => {
    if (!veraPlayer) return;
    switch (command) {
      case 'pause': await veraPlayer.pause(); break;
      case 'resume': await veraPlayer.resume(); break;
      case 'next': await veraPlayer.nextTrack(); break;
      case 'previous': await veraPlayer.previousTrack(); break;
      case 'volume':
        if (!Number.isFinite(Number(value))) throw new Error('Invalid volume');
        await veraPlayer.setVolume(Math.max(0, Math.min(1, Number(value))));
        break;
      default: throw new Error('Unknown player command: ' + command);
    }
  }).catch(error => {
    playerPost({ event: 'command_error', message: String(error) });
  });
  return veraCommandQueue;
};

// The constructor's getOAuthToken callback above normally asks Swift immediately.
// This function is kept separate so tests can check the public JS surface.
window.veraStopPlayer = function () {
  if (veraPlayer) veraPlayer.disconnect();
  veraPlayer = null;
  playerStatus('Disconnected from Vera’s player.');
};

document.getElementById('enable').addEventListener('click', () => {
  if (!veraPlayer) return;
  veraPlayer.activateElement();
  document.getElementById('enable').disabled = true;
  playerStatus('Vera is ready. Ask her to play something.');
  playerPost({ event: 'activated' });
});
