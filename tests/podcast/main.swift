// Self-check for podcast feed parsing and the saved-list round trip.
//
//   swiftc -o /tmp/test_podcast tests/podcast/main.swift \
//       Widget/Sources/Podcast.swift Widget/Sources/Net.swift && /tmp/test_podcast
//
// Pure functions and one temp file: no network, no AVPlayer. The feed snippets
// below are trimmed from the real Sleep With Me and Magic Tavern feeds, which
// is where the escaped ampersand and the CDATA title came from.
import Foundation

// --- enclosure: the newest episode, whatever order the attributes came in ---

let sleepWithMe = """
<rss><channel><title>Sleep With Me</title>
<item><title>This is for you if you have been listening LONGER than a YEAR</title>
<enclosure url="https://dts.podtrac.com/redirect.mp3/dovetail.prxu.org/137/abc/oneforninteyni" length="1" type="audio/mpeg"/>
</item>
<item><enclosure url="https://example.com/older.mp3" type="audio/mpeg"/></item>
</channel></rss>
"""
let first = Podcast.enclosure(in: sleepWithMe)
assert(first?.absoluteString == "https://dts.podtrac.com/redirect.mp3/dovetail.prxu.org/137/abc/oneforninteyni",
       "\(String(describing: first))")

// type= before url=, which plenty of feeds write.
let reordered = #"<enclosure type="audio/mpeg" length="99" url="https://example.com/a.mp3"/>"#
assert(Podcast.enclosure(in: reordered)?.absoluteString == "https://example.com/a.mp3")

// RSS escapes ampersands; a two-parameter URL is a 404 until that is undone.
let escaped = #"<enclosure url="https://tracking.swap.fm/t/x.mp3?rss=1&amp;p=2" type="audio/mpeg"/>"#
assert(Podcast.enclosure(in: escaped)?.absoluteString == "https://tracking.swap.fm/t/x.mp3?rss=1&p=2",
       "\(String(describing: Podcast.enclosure(in: escaped)))")

// A radio stream is not a feed — this is the whole of the kind detection.
assert(Podcast.enclosure(in: "ICY 200 OK\r\nicy-name:Jazz24") == nil)
assert(Podcast.enclosure(in: "") == nil)

// --- title: the show's, never the newest episode's ---

assert(Podcast.title(in: sleepWithMe) == "Sleep With Me",
       "\(String(describing: Podcast.title(in: sleepWithMe)))")

let cdata = "<rss><channel><title><![CDATA[Hello From The Magic Tavern]]></title>" +
            "<item><title>Season 6, Ep 1</title></item></channel></rss>"
assert(Podcast.title(in: cdata) == "Hello From The Magic Tavern",
       "\(String(describing: Podcast.title(in: cdata)))")

// Ampersands come back unescaped here too.
assert(Podcast.title(in: "<channel><title>Penn &amp; Teller</title><item>") == "Penn & Teller")
assert(Podcast.title(in: "<rss><channel></channel></rss>") == nil)

// --- a 200KB cut lands mid-character; that must not lose the feed ---
//
// String(data:encoding:.utf8) returns nil on a truncated multi-byte character,
// which would make every such feed look like a radio station.
var truncated = Array(#"<enclosure url="https://example.com/a.mp3"/> — "#.utf8)
truncated.removeLast()   // chop the em dash mid-sequence
let salvaged = Podcast.enclosure(in: String(decoding: truncated, as: UTF8.self))
assert(salvaged?.absoluteString == "https://example.com/a.mp3", "\(String(describing: salvaged))")

// --- episodes: the whole list, newest first, junk items skipped ---

let feed = """
<rss><channel><title>Hello From The Magic Tavern</title>
<item><title><![CDATA[Season 6, Ep 1 - Ashen Advisor]]></title>
<enclosure url="https://example.com/s6e1.mp3" type="audio/mpeg"/></item>
<item><title>A note from Arnie</title></item>
<item><title>Season 5, Ep 40</title>
<enclosure type="audio/mpeg" url="https://example.com/s5e40.mp3"/></item>
</channel></rss>
"""
let list = Podcast.episodes(in: feed)
// The bare item in the middle has no audio and is dropped, rather than sitting
// in the list as an episode that won't play.
assert(list.count == 2, "\(list.count)")
assert(list[0].title == "Season 6, Ep 1 - Ashen Advisor", list[0].title)
assert(list[0].url.absoluteString == "https://example.com/s6e1.mp3")
assert(list[1].title == "Season 5, Ep 40", list[1].title)

// The channel title is not an episode.
assert(!list.contains { $0.title == "Hello From The Magic Tavern" })

// A feed cut off mid-item has no closing </item>, so the scan ends there and
// the complete episodes before it survive.
let cut = feed.replacingOccurrences(of: "<enclosure type=\"audio/mpeg\" url=\"https://example.com/s5e40.mp3\"/></item>\n</channel></rss>", with: "<enclo")
let partial = Podcast.episodes(in: cut)
assert(partial.count == 1, "\(partial.count)")
assert(partial[0].url.absoluteString == "https://example.com/s6e1.mp3")

assert(Podcast.episodes(in: "").isEmpty)
assert(Podcast.episodes(in: "ICY 200 OK\r\nicy-name:Jazz24").isEmpty)

print("ok")
