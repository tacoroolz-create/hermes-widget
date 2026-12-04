import Foundation

// Spotify player state transitions and request construction. No network, token,
// Keychain, or real audio involved; the listening check is deliberately human.
var state = SpotifyPlayerState()
assert(state.status == .idle && state.deviceID == nil)
state.begin()
assert(state.status == .connecting)
state.apply(["event": "ready", "device_id": "vera-device-1"])
assert(state.status == .ready && state.deviceID == "vera-device-1")
assert(!state.activated)
state.apply(["event": "activated"])
assert(state.activated && state.detail == "Vera is ready to play")
state.apply(["event": "state", "paused": false])
assert(state.detail == "Playing in Vera")
state.apply(["event": "state", "paused": true])
assert(state.detail == "Paused in Vera")

// Offline clears the id: a subsequent play cannot silently target an old device.
state.apply(["event": "not_ready"])
assert(state.status == .offline && state.deviceID == nil)
state.apply(["event": "ready", "device_id": "vera-device-2"])
assert(state.deviceID == "vera-device-2")
state.apply(["event": "error", "message": "Premium required"])
assert(state.status == .failed && state.deviceID == nil && state.detail == "Premium required")

// Reconnect is a clean new attempt, including the audio-gesture state.
state.begin()
assert(state.status == .connecting && !state.activated)

// Playback metadata and the optimistic post-Web-API playing state.
var playing = SpotifyPlayerState()
playing.apply(["event": "ready", "device_id": "vera-device"])
playing.notePlaybackStarted(track: "Master of Puppets")
assert(playing.isPlaying && playing.currentTrack == "Master of Puppets")
playing.apply(["event": "state", "paused": false, "track": "Master of Puppets", "artist": "Metallica"])
assert(playing.displayTrack == "Master of Puppets by Metallica")
playing.apply(["event": "command_error", "message": "harmless command failure"])
assert(playing.status == .ready && playing.deviceID == "vera-device")

// The critical duck invariant: a wake pause resumes only if nothing countermands it.
var duck = SpotifyDuckState()
assert(!duck.duck(isPlaying: false))             // never starts paused music
assert(duck.duck(isPlaying: true))               // wake sends pause once
assert(!duck.duck(isPlaying: true))              // repeated wake is idempotent
assert(duck.unduck())                            // reply completion resumes once
assert(!duck.unduck())

// "Pause the music" while wake-ducked sends no second pause and cancels resume.
assert(duck.duck(isPlaying: true))
assert(!duck.userPause(wasPlaying: false))
assert(duck.userPaused && !duck.isDucked)
assert(!duck.unduck())
duck.clearForExplicitPlaybackControl()
assert(duck.userPause(wasPlaying: true))          // ordinary playing pause
assert(!duck.unduck())                            // no wake, nothing to resume
duck.clearForExplicitPlaybackControl()

// A new wake after a deliberate pause cannot start the music again.
assert(!duck.duck(isPlaying: false))
assert(!duck.unduck())

let remote = SpotifyController.playbackURL(deviceID: nil)
assert(remote?.absoluteString == "https://api.spotify.com/v1/me/player/play")
let local = SpotifyController.playbackURL(deviceID: "vera device/1")
assert(local?.path == "/v1/me/player/play")
let query = URLComponents(url: local!, resolvingAgainstBaseURL: false)?.queryItems
assert(query?.count == 1 && query?[0].name == "device_id" && query?[0].value == "vera device/1")
assert(SpotifyController.scopes.split(separator: " ").contains("streaming"))

// Exact names play. A title buried in the sentence does not. A weak
// sound-alike is a question. "playlist" in the query prefers the list.
let album = SpotifyController.choose(
    query: "kind of blue",
    tracks: [("Blue", "spotify:track:blue")],
    playlists: [("Kind of Blue", "spotify:playlist:kob")])
assert(album?.action == .play && album?.name == "Kind of Blue" && album?.playlist == true,
       "\(String(describing: album))")

let buried = SpotifyController.choose(
    query: "kind of blue",
    tracks: [("Blue", "spotify:track:blue")],
    playlists: [])
assert(buried == nil, "substring title played: \(String(describing: buried))")

let exact = SpotifyController.choose(
    query: "master of puppets",
    tracks: [("Master of Puppets", "spotify:track:mop"), ("Puppets", "spotify:track:p")],
    playlists: [("Metal", "spotify:playlist:m")])
assert(exact?.action == .play && exact?.name == "Master of Puppets" && exact?.playlist == false)

let remaster = SpotifyController.choose(
    query: "bohemian rhapsody",
    tracks: [("Bohemian Rhapsody - 2011 Remaster", "spotify:track:br")],
    playlists: [])
assert(remaster?.action == .play && remaster?.name == "Bohemian Rhapsody - 2011 Remaster")

let weakTrack = SpotifyController.choose(
    query: "plaza won",
    tracks: [("The Plaza One Show", "spotify:track:pos")],
    playlists: [("Discover Weekly", "spotify:playlist:dw")])
assert(weakTrack?.action == .suggest && weakTrack?.name == "The Plaza One Show" && weakTrack?.playlist == false,
       "\(String(describing: weakTrack))")

let nowhere = SpotifyController.choose(
    query: "nightwave",
    tracks: [("Kragujevac Plaza Radio", "spotify:track:x")],
    playlists: [])
assert(nowhere == nil)

let listed = SpotifyController.choose(
    query: "kind of blue playlist",
    tracks: [("Kind of Blue", "spotify:track:kob")],
    playlists: [("Kind of Blue", "spotify:playlist:kob")])
assert(listed?.action == .play && listed?.playlist == true && listed?.name == "Kind of Blue",
       "\(String(describing: listed))")

print("ok — Spotify player states, device playback URL, track state, wake duck/pause/resume invariants")
