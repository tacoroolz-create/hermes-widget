// Playlist parsing and the header check in front of a stream.
// No network and no AVPlayer — RadioController uses these before it plays.
//
//   swiftc -o /tmp/test_stream tests/stream/main.swift \
//       Widget/Sources/StreamList.swift && /tmp/test_stream
import Foundation

let base = URL(string: "http://example.com/stations/jazz.m3u")!

let pls = Data("""
[playlist]
NumberOfEntries=2
File1=http://one.example/stream
Title1=One
File2=http://two.example/stream
""".utf8)
assert(StreamList.streams(in: pls, base: base).map(\.absoluteString) == [
    "http://one.example/stream", "http://two.example/stream",
])

let m3u = Data("""
#EXTM3U
#EXTINF:-1,Jazz
http://jazz.example/live
#EXTINF:-1,Relative
alt.mp3
""".utf8)
let urls = StreamList.streams(in: m3u, base: base)
assert(urls.map(\.absoluteString) == [
    "http://jazz.example/live", "http://example.com/stations/alt.mp3",
], "\(urls)")
// A playlist file is not a directory. Sibling, child, and parent paths
// resolve against the folder that contains the .m3u.
assert(StreamList.resolve("alt.mp3", base: base)?.absoluteString
       == "http://example.com/stations/alt.mp3")
assert(StreamList.resolve("nested/alt.mp3", base: base)?.absoluteString
       == "http://example.com/stations/nested/alt.mp3")
assert(StreamList.resolve("../live.mp3", base: base)?.absoluteString
       == "http://example.com/live.mp3")

assert(StreamList.classify(status: 200, contentType: "audio/mpeg", icy: false,
                           url: base, body: Data()) == .audio)
// The address ends in .m3u. An explicit audio type, including one with
// parameters, and an ICY header still mean a stream. The extension is only
// the answer when the type is missing or generic.
assert(StreamList.classify(status: 200, contentType: "audio/mpeg; charset=binary",
                           icy: false, url: base, body: Data()) == .audio)
assert(StreamList.classify(status: 200, contentType: nil, icy: true,
                           url: base, body: Data()) == .audio)
assert(StreamList.classify(status: 200, contentType: "application/octet-stream",
                           icy: false, url: base, body: Data()) == .playlist)
assert(StreamList.classify(status: 200, contentType: "audio/x-scpls", icy: false,
                           url: base, body: Data()) == .playlist)
assert(StreamList.classify(status: 200, contentType: nil, icy: true,
                           url: URL(string: "http://s.example/live")!, body: Data()) == .audio)
assert(StreamList.classify(status: 404, contentType: "text/html", icy: false,
                           url: base, body: Data("<html>nope</html>".utf8)) == .reject)
assert(StreamList.classify(status: 200, contentType: "text/html", icy: false,
                           url: base, body: Data("<html>not a station</html>".utf8)) == .reject)
assert(StreamList.classify(status: 200, contentType: nil, icy: false,
                           url: URL(string: "http://s.example/x.m3u")!, body: Data()) == .playlist)
assert(StreamList.classify(status: 200, contentType: nil, icy: false,
                           url: URL(string: "http://s.example/live")!, body: Data()) == .inconclusive)

print("stream ok")
