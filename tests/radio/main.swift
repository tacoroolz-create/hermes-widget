// Self-check for radio station name normalization and ranking.
//
//   swiftc -o /tmp/test_radio tests/radio/main.swift \
//       Widget/Sources/RadioController.swift Widget/Sources/SpeechMatch.swift \
//       Widget/Sources/StreamList.swift Widget/Sources/Podcast.swift \
//       Widget/Sources/Net.swift && /tmp/test_radio
//
// Pure functions only: no network, no AVPlayer. Same asserts-and-a-main shape
// as tests/schedule next door.
import Foundation

typealias Station = RadioController.Station

func station(_ name: String) -> Station {
    Station(name: name, url: URL(string: "http://example.com/s")!, tags: [], country: "")
}

func names(_ s: [Station]) -> [String] { s.map { $0.name } }

// --- normalize: the spoken/written gap collapses ---
let plaza = RadioController.normalize("plaza one")
assert(plaza == "plazaone", plaza)
assert(RadioController.normalize("Plaza.One") == "plazaone")
assert(RadioController.normalize("PLAZA-ONE") == "plazaone")
assert(RadioController.normalize("Jazz24") == "jazz24")
assert(RadioController.normalize("  ") == "")

// --- ranked: exact before partial, unrelated dropped ---
let results = [
    station("Kragujevac Plaza Radio"),   // unrelated
    station("Plaza One 128k MP3"),       // partial
    station("plaza.one"),                // exact once normalized
    station("99.9 Plaza Radio Valencia"),// unrelated
]
let ranked = RadioController.ranked(results, matching: "plaza one")
assert(names(ranked) == ["plaza.one", "Plaza One 128k MP3"], "\(names(ranked))")

// Popularity order survives within a tier.
let twoPartial = RadioController.ranked(
    [station("Plaza One HLS"), station("Plaza One 128k MP3")], matching: "plaza one")
assert(names(twoPartial) == ["Plaza One HLS", "Plaza One 128k MP3"], "\(names(twoPartial))")

// Nothing related → empty, rather than a confidently wrong station.
assert(RadioController.ranked(results, matching: "nightwave").isEmpty)
assert(RadioController.ranked(results, matching: "  ").isEmpty)

// A misheard name joins the phonetic tier, behind real substring hits.
let heard = RadioController.ranked(
    [station("Kragujevac Plaza Radio"), station("Plaza One")], matching: "plasa one")
assert(names(heard) == ["Plaza One"], "\(names(heard))")
// Sure sound-alike plays; a weaker one is a question.
assert(SpeechMatch.nameScore("plasa one", "Plaza One") >= 0.86)
assert(RadioController.confirmable([station("Plaza One")], matching: "plasa one") == nil)
let show = station("The Plaza One Show")
let weakScore = SpeechMatch.nameScore("plaza won", show.name)
assert(weakScore >= 0.72 && weakScore < 0.86, "weak score \(weakScore)")
assert(RadioController.confirmable([show], matching: "plaza won")?.name == show.name)
assert(RadioController.confirmable(results, matching: "plaza one") == nil)

// Failover walks at most five, and a podcast stays in the slice so the
// feed path can play it instead of probing the RSS URL as audio.
let many = (1...8).map { station("S\($0)") }
assert(names(RadioController.stationsToTry(many, from: 0)) == ["S1", "S2", "S3", "S4", "S5"])
assert(names(RadioController.stationsToTry(many, from: 6)) == ["S7", "S8"])
assert(RadioController.stationsToTry(many, from: 8).isEmpty)
let podcast = RadioController.Station(name: "Sleep", url: URL(string: "https://example.com/feed")!,
                                      tags: [], country: "", kind: .podcast)
assert(RadioController.stationsToTry([podcast, station("Jazz")], from: 0).map(\.kind) == [.podcast, .station])
assert(RadioController.gaveUpLine(tries: 1, hadStarted: false) == "That station isn't responding.")
assert(RadioController.gaveUpLine(tries: 5, hadStarted: false)
       == "I tried 5 stations and none of them are responding.")
assert(RadioController.gaveUpLine(tries: 2, hadStarted: true)
       == "That station dropped, and I don't have another one to try.")

// --- favorites round trip: kinds persist, deletes stick, old files still read ---

let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("hermes-favs-\(UUID().uuidString).json")
let radio = RadioController()
radio.favoritesURL = tmp
defer { try? FileManager.default.removeItem(at: tmp) }

assert(radio.favorites().isEmpty)   // no file yet is not a crash

let feed = URL(string: "https://rss.art19.com/hello-from-magic-tavern")!
let stream = URL(string: "http://live.example.com/jazz")!
radio.addFavorite(name: "Hello From The Magic Tavern", url: feed, kind: .podcast)
radio.addFavorite(name: "Jazz24", url: stream)

// The kind is what tells playback whether to resolve a feed or open audio, so
// it has to survive the file.
assert(radio.favorites().map { $0.kind } == [.podcast, .station],
       "\(radio.favorites().map { $0.kind })")
assert(radio.favoriteNamed("magic tavern")?.kind == .podcast)
assert(radio.favoriteNamed("jazz")?.kind == .station)

// Dedupe on URL, not name.
radio.addFavorite(name: "Magic Tavern again", url: feed, kind: .podcast)
assert(radio.favorites().count == 2)

radio.removeFavorite(url: feed)
assert(radio.favorites().map { $0.name } == ["Jazz24"], "\(radio.favorites().map { $0.name })")
assert(radio.favoriteNamed("magic tavern") == nil)

// His substring pass still plays. A sound-alike he would miss asks.
assert(radio.bestFavorite("jazz")?.station.name == "Jazz24")
assert((radio.bestFavorite("jazz")?.score ?? 0) >= 0.86)
radio.addFavorite(name: "The Plaza One Show", url: URL(string: "http://plaza.example/one")!)
let sureFav = radio.bestFavorite("plaza one")
assert(sureFav?.station.name == "The Plaza One Show", "\(sureFav?.station.name ?? "")")
assert((sureFav?.score ?? 0) >= 0.86)
let fuzzyFav = radio.bestFavorite("plaza won")
assert(fuzzyFav?.station.name == "The Plaza One Show")
assert((fuzzyFav?.score ?? 1) < 0.86, "weak favorite should ask, score \(fuzzyFav?.score ?? -1)")
assert(radio.bestFavorite("nightwave") == nil)

// A file written before podcasts existed has no "kind" — those are stations,
// not a parse failure that drops the entry.
let legacy = #"[{"name":"Plaza One","url":"http://plaza.one/mp3"}]"#
try! legacy.write(to: tmp, atomically: true, encoding: .utf8)
assert(radio.favorites().count == 1, "legacy entry dropped")
assert(radio.favorites()[0].kind == .station)

// A corrupt file is an empty list, never a crash.
try! "{ not json".write(to: tmp, atomically: true, encoding: .utf8)
assert(radio.favorites().isEmpty)

// --- resume position: what counts as a place worth coming back to ---

let posFile = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("hermes-pos-\(UUID().uuidString).json")
radio.positionsURL = posFile
defer { try? FileManager.default.removeItem(at: posFile) }

let ep = URL(string: "https://example.com/s6e1.mp3")!
assert(radio.position(for: ep) == nil)   // never started

func writePositions(_ d: [String: Double]) {
    try! JSONSerialization.data(withJSONObject: d).write(to: posFile)
}

// Forty minutes in is a place to come back to.
writePositions([ep.absoluteString: 2400])
assert(radio.position(for: ep) == 2400)

// Ten seconds in is not — resuming there is indistinguishable from starting,
// and costs a seek that can only go wrong.
writePositions([ep.absoluteString: 10])
assert(radio.position(for: ep) == nil)

// A different episode of the same show has its own place.
let other = URL(string: "https://example.com/s5e40.mp3")!
writePositions([ep.absoluteString: 2400, other.absoluteString: 61])
assert(radio.position(for: ep) == 2400)
assert(radio.position(for: other) == 61)

// A corrupt file loses places, not the app.
try! "not json".write(to: posFile, atomically: true, encoding: .utf8)
assert(radio.position(for: ep) == nil)

print("ok")
