import AVFoundation
import Foundation

/// Speech-to-text through some other service on the machine.
///
/// Apple's on-device recogniser is the default and needs nothing, but it is
/// only as good as the language pack installed for it, and it cannot be
/// swapped. Anything that speaks the OpenAI `/v1/audio/transcriptions` shape —
/// Voicebox, whisper.cpp's server, faster-whisper, a local proxy in front of
/// something else — becomes usable by typing its address in. That is the whole
/// integration: a URL, a multipart POST of one utterance, a string back.
///
/// Streaming partial results is deliberately not attempted. Every one of these
/// services segments differently, and an utterance delimited by the noise gate
/// is a whole sentence — which is what the wake word needs anyway.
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
