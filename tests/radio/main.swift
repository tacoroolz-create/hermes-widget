// Self-check for radio station name normalization and ranking.
//
//   swiftc -o /tmp/test_radio tests/radio/main.swift \
//       Widget/Sources/RadioController.swift && /tmp/test_radio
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

print("ok")
