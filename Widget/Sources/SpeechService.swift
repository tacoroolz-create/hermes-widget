import AVFoundation
import Foundation

/// Speech through some other service on the machine — both directions.
///
/// Apple's on-device recogniser and synthesiser are the defaults and need
/// nothing, but they are only as good as the language pack installed for them,
/// and neither can be swapped. Anything that speaks the OpenAI shape —
/// `/v1/audio/transcriptions` for listening, `/v1/audio/speech` for talking —
/// becomes usable by typing its address in: whisper.cpp's server, Kokoro,
/// faster-whisper, a local proxy in front of something else. That is the whole
/// integration: a URL, one POST, audio or a string back.
///
/// Streaming is deliberately not attempted in either direction. Every one of
/// these services segments differently, and an utterance delimited by the noise
/// gate is a whole sentence — which is what the wake word needs anyway.
enum SpeechService {
    /// What capture is asked for when a service is doing the listening: WAV's
    /// own format, so encoding is a header and a memcpy. Whisper resamples to
    /// 16 kHz mono regardless, so sending anything richer is wasted bytes.
    static let sampleRate = 16000.0
    static let captureSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]

    /// Send one utterance. `completion` runs on the main queue; nil means the
    /// service could not be reached or said nothing.
    static func transcribe(_ pcm: Data, to endpoint: String,
                           completion: @escaping (String?) -> Void) {
        guard let url = URL(string: endpoint), url.scheme?.hasPrefix("http") == true else {
            return DispatchQueue.main.async { completion(nil) }
        }
        let boundary = "hermes-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("multipart/form-data; boundary=\(boundary)",
                         forHTTPHeaderField: "Content-Type")
        request.httpBody = body(wav(pcm), boundary: boundary)

        URLSession.shared.dataTask(with: request) { data, response, error in
            let text = data.flatMap { transcript(in: $0) }
            if text == nil {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                NSLog("voice: transcription failed (HTTP \(code)) — "
                      + (error?.localizedDescription ?? "no text in the reply"))
            }
            DispatchQueue.main.async { completion(text) }
        }.resume()
    }

    /// These services all answer `{"text": "..."}`, and the ones that wrap it
    /// in something larger still put the whole transcript under that key.
    private static func transcript(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String
        else { return nil }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private static func body(_ file: Data, boundary: String) -> Data {
        var body = Data()
        func part(_ text: String) { body.append(Data(text.utf8)) }
        // `model` is required by the OpenAI shape and ignored by every local
        // server, which serves whatever model it was started with.
        part("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n")
        part("--\(boundary)\r\nContent-Disposition: form-data; "
             + "name=\"file\"; filename=\"speech.wav\"\r\n"
             + "Content-Type: audio/wav\r\n\r\n")
        body.append(file)
        part("\r\n--\(boundary)--\r\n")
        return body
    }

    // MARK: - Speaking

    /// A voice the server offers. `id` is what goes in the request, `label` is
    /// what the menu shows — Kokoro's own listing names them ("British Female —
    /// Isabella"), and `bf_isabella` alone is not a thing to pick from a menu.
    struct Voice {
        let id: String, label: String
    }

    /// The voices offered in the menu, refilled whenever the menu opens. Held
    /// here rather than fetched on demand for the same reason `Voicebox.profiles`
    /// is: `menuNeedsUpdate` cannot wait on the network.
    private(set) static var voices: [Voice] = []

    /// Main queue, both the fetch and the completion. A server that does not
    /// answer this is not an OpenAI-shaped speech server, and the empty list is
    /// what keeps its section out of the voice menu.
    static func refreshVoices(_ base: String, completion: @escaping () -> Void = {}) {
        guard let url = endpoint(base, "v1/audio/voices") else {
            voices = []
            return completion()
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let json = data.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            // Two shapes in the wild: `{"voices": {"id": "label"}}` from a
            // hand-written server, `{"voices": ["id", …]}` from Kokoro-FastAPI.
            // Both are the same list; only one of them brought names.
            let found: [Voice]
            if let named = json?["voices"] as? [String: String] {
                found = named.sorted { $0.key < $1.key }.map { Voice(id: $0.key, label: $0.value) }
            } else if let ids = json?["voices"] as? [String] {
                found = ids.sorted().map { Voice(id: $0, label: $0) }
            } else {
                found = []
            }
            DispatchQueue.main.async {
                voices = found
                completion()
            }
        }.resume()
    }

    /// One line, spoken in one voice, as a finished audio file. `completion`
    /// runs on the main queue; nil means the server could not be reached,
    /// refused, or answered with something that is not audio.
    static func speak(_ text: String, to base: String, voice: String,
                      completion: @escaping (Data?) -> Void) {
        func fail(_ why: String) {
            NSLog("voice: speech server — \(why)")
            DispatchQueue.main.async { completion(nil) }
        }
        guard let url = endpoint(base, "v1/audio/speech") else {
            return fail("bad address “\(base)”")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Generation is not streamed, and a CPU-only model reads a long reply in
        // about the time it takes to say it. A cold start on top of that is what
        // the two minutes are for.
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            // `model` is required by the shape and ignored by every local
            // server, which serves whatever it was started with.
            "model": "kokoro",
            "input": String(text.prefix(2000)),
            "voice": voice,
            "response_format": "wav",
        ])

        URLSession.shared.dataTask(with: request) { data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data, !data.isEmpty, (200..<300).contains(code) else {
                let detail = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                return fail("HTTP \(code) \(error?.localizedDescription ?? detail.prefix(200).description)")
            }
            // An error comes back as JSON with a 200 from more than one of these
            // servers; audio never parses as JSON, so this is the whole check.
            if (try? JSONSerialization.jsonObject(with: data)) != nil {
                return fail(String(data: data.prefix(200), encoding: .utf8) ?? "not audio")
            }
            DispatchQueue.main.async { completion(data) }
        }.resume()
    }

    /// The address is typed by hand, so it arrives with or without a scheme and
    /// with or without a trailing slash — "127.0.0.1:8021" is what someone reads
    /// off a server's own banner.
    ///
    /// A known API path on the end is trimmed back off, because the other thing
    /// people paste is the endpoint from the server's docs, and every path here
    /// hangs off the base rather than off `/v1/audio/speech`.
    static func endpoint(_ base: String, _ path: String) -> URL? {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        for tail in ["/v1/audio/speech", "/v1/audio/voices", "/generate", "/speak"]
        where text.hasSuffix(tail) {
            text.removeLast(tail.count)
        }
        guard let url = URL(string: path.isEmpty ? text : text + "/" + path),
              url.scheme?.hasPrefix("http") == true, url.host != nil
        else { return nil }
        return url
    }

    /// A 44-byte canonical WAV header in front of the samples. Everything here
    /// is fixed by `captureSettings` above, so there is nothing to negotiate.
    static func wav(_ pcm: Data) -> Data {
        var out = Data()
        func ascii(_ s: String) { out.append(Data(s.utf8)) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        let rate = UInt32(sampleRate)
        ascii("RIFF"); u32(UInt32(36 + pcm.count)); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(1)
        u32(rate); u32(rate * 2); u16(2); u16(16)
        ascii("data"); u32(UInt32(pcm.count))
        out.append(pcm)
        return out
    }
}
