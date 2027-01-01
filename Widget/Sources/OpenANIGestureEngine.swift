import AVFoundation
import CoreML
import Foundation
import simd

// MARK: - OpenANI-1 Model Stats (body.json)

struct OpenANIBodyStats: Decodable, Sendable {
    let mean: [Float]
    let std: [Float]
    let mel_mean: Float
    let mel_std: Float
    let latent_std: Float
    let rest: [[Float]]
    let offsets: [[Float]]
    let parents: [Int]
    let null_style: Int

    var flatRest: [Float] { rest.flatMap { $0 } }
    var flatOffsets: [Float] { offsets.flatMap { $0 } }
}

// MARK: - Decoded 30 fps Pose Frame

struct OpenANIPoseFrame: Sendable {
    /// Tethered root position in OpenANI meters (X left, Y up, Z forward).
    var rootPosition: SIMD3<Float>
    /// 61 bone quaternions: bone 0 is tethered pelvis world rotation, 1...60 are local rotations.
    var rotations: [simd_quatf]

    var isFinite: Bool {
        guard rootPosition.x.isFinite, rootPosition.y.isFinite, rootPosition.z.isFinite,
              rotations.count == 61 else { return false }
        for q in rotations {
            let v = q.vector
            if !v.x.isFinite || !v.y.isFinite || !v.z.isFinite || !v.w.isFinite {
                return false
            }
        }
        return true
    }
}

// MARK: - Steering & Audio Conditioning

struct OpenANISteering: Sendable {
    var walk: Bool = false
    var turn: Bool = false
}

struct OpenANICondition: Sendable {
    let mel: [Float]       // 80 * 72 = 5760
    let turn: Int32        // 0 = speaking, 1 = pause, 2 = silent
    let remaining: [Float] // [2]
    let speaking: Bool
}

/// Computes Uvi's 24 kHz 80x72 log-mel spectrogram from live TTS PCM buffers.
final class OpenANIMelConditioner: @unchecked Sendable {
    static let targetSampleRate: Double = 24_000.0
    static let spectrumSamples = 71 * 400 + 1024 // 29,424 samples (~1.226 s at 24 kHz)
    static let melFrames = 72
    static let melBins = 80
    static let fftSize = 1024

    private let window: [Float]
    private let filters: [[(Int, Float)]]
    private let melMean: Float
    private let melStd: Float
    private let silenceValue: Float

    private let bitReverse: [Int]
    private let twiddleCos: [Double]
    private let twiddleSin: [Double]

    private let lock = NSLock()
    private var ring: [Float]
    private var writePos = 0
    private var totalWritten = 0
    private var lastPCMTime: Date = .distantPast

    init?(melBankURL: URL, stats: OpenANIBodyStats) {
        guard let data = try? Data(contentsOf: melBankURL),
              data.count == (1024 + 80 * 513) * MemoryLayout<Float>.size else {
            return nil
        }
        let bank: [Float] = data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self))
        }
        self.window = Array(bank[0..<1024])
        var builtFilters: [[(Int, Float)]] = []
        builtFilters.reserveCapacity(80)
        for i in 0..<80 {
            var bins: [(Int, Float)] = []
            let base = 1024 + i * 513
            for j in 0...512 {
                let w = bank[base + j]
                if w != 0 { bins.append((j, w)) }
            }
            builtFilters.append(bins)
        }
        self.filters = builtFilters
        self.melMean = stats.mel_mean
        self.melStd = stats.mel_std
        self.silenceValue = (logf(1e-5) - stats.mel_mean) / stats.mel_std

        var rev = [Int](repeating: 0, count: 1024)
        for i in 0..<1024 {
            var x = i
            var r = 0
            for _ in 0..<10 {
                r = (r << 1) | (x & 1)
                x >>= 1
            }
            rev[i] = r
        }
        self.bitReverse = rev
        self.twiddleCos = (0..<1024).map { cos(-Double($0) * Double.pi / 512.0) }
        self.twiddleSin = (0..<1024).map { sin(-Double($0) * Double.pi / 512.0) }
        self.ring = [Float](repeating: 0, count: Self.spectrumSamples)
    }

    func reset() {
        lock.lock()
        ring.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        writePos = 0
        totalWritten = 0
        lastPCMTime = .distantPast
        lock.unlock()
    }

    /// Appends an AVAudioPCMBuffer from Voice's playback tap, downmixing to mono
    /// and linearly resampling to 24 kHz.
    func append(buffer: AVAudioPCMBuffer) {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0, let channelData = buffer.floatChannelData else { return }
        let channels = max(1, Int(buffer.format.channelCount))
        let srcRate = buffer.format.sampleRate
        guard srcRate > 1000 else { return }

        var mono = [Float](repeating: 0, count: frameCount)
        if channels == 1 {
            let src = channelData[0]
            for i in 0..<frameCount { mono[i] = src[i] }
        } else {
            let inv = 1.0 / Float(channels)
            for c in 0..<channels {
                let src = channelData[c]
                for i in 0..<frameCount { mono[i] += src[i] * inv }
            }
        }
        appendMono(mono, sampleRate: srcRate)
    }

    func appendMono(_ mono: [Float], sampleRate: Double) {
        guard !mono.isEmpty, sampleRate > 1000 else { return }
        let ratio = sampleRate / Self.targetSampleRate
        let outCount = max(1, Int(Double(mono.count) / ratio))
        var resampled = [Float](repeating: 0, count: outCount)
        if abs(ratio - 1.0) < 1e-4 {
            resampled = mono
        } else {
            let maxIdx = mono.count - 1
            for i in 0..<outCount {
                let pos = Double(i) * ratio
                let idx = min(maxIdx, Int(pos))
                let next = min(maxIdx, idx + 1)
                let frac = Float(pos - Double(idx))
                resampled[i] = mono[idx] + (mono[next] - mono[idx]) * frac
            }
        }

        lock.lock()
        let n = ring.count
        for s in resampled {
            ring[writePos] = s
            writePos = (writePos + 1) % n
        }
        totalWritten += resampled.count
        lastPCMTime = Date()
        lock.unlock()
    }

    func condition(speaking: Bool) -> OpenANICondition {
        guard speaking else {
            return OpenANICondition(
                mel: [Float](repeating: silenceValue, count: Self.melBins * Self.melFrames),
                turn: 2,
                remaining: [-0.5, 1.0],
                speaking: false
            )
        }

        var pcm = [Float](repeating: 0, count: Self.spectrumSamples)
        let hasRecentPCM: Bool
        lock.lock()
        hasRecentPCM = totalWritten > 0 && Date().timeIntervalSince(lastPCMTime) < 0.6
        if hasRecentPCM {
            let n = ring.count
            let tail = n - writePos
            for i in 0..<tail { pcm[i] = ring[writePos + i] }
            for i in 0..<writePos { pcm[tail + i] = ring[i] }
        }
        lock.unlock()

        if !hasRecentPCM {
            // Live TTS hasn't delivered audio frames yet (or routed outside AVAudioEngine):
            // supply active speaking turn state so OpenANI-1 still produces natural gestures.
            return OpenANICondition(
                mel: [Float](repeating: silenceValue, count: Self.melBins * Self.melFrames),
                turn: 0,
                remaining: [1.0, 1.0],
                speaking: true
            )
        }

        // Compute RMS over the latest ~200 ms to distinguish active speech vs brief pause.
        let tailStart = max(0, pcm.count - 4800)
        var energy: Float = 0
        for i in tailStart..<pcm.count { energy += pcm[i] * pcm[i] }
        let rms = sqrtf(energy / Float(pcm.count - tailStart))
        let turn: Int32 = rms > 0.004 ? 0 : 1

        return OpenANICondition(
            mel: computeMel(pcm: pcm),
            turn: turn,
            remaining: [1.0, 1.0],
            speaking: true
        )
    }

    private func computeMel(pcm: [Float]) -> [Float] {
        var re = [Double](repeating: 0, count: 1024)
        var im = [Double](repeating: 0, count: 1024)
        var out = [Float](repeating: silenceValue, count: Self.melBins * Self.melFrames)

        for t in 0..<Self.melFrames {
            im.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
            let baseOffset = 400 * t
            for i in 0..<1024 {
                re[bitReverse[i]] = Double(pcm[baseOffset + i] * window[i])
            }
            var n = 2
            while n <= 1024 {
                let step = 1024 / n
                let half = n / 2
                var base = 0
                while base < 1024 {
                    var k = 0
                    for i in base..<(base + half) {
                        let j = i + half
                        let c = twiddleCos[k]
                        let s = twiddleSin[k]
                        let a = re[j] * c - im[j] * s
                        let b = im[j] * c + re[j] * s
                        re[j] = re[i] - a
                        im[j] = im[i] - b
                        re[i] += a
                        im[i] += b
                        k += step
                    }
                    base += n
                }
                n <<= 1
            }

            var mag = [Float](repeating: 0, count: 513)
            for i in 0...512 {
                mag[i] = Float(hypot(re[i], im[i]))
            }
            for bin in 0..<Self.melBins {
                var m: Float = 0
                for (j, w) in filters[bin] {
                    m += w * mag[j]
                }
                out[bin * Self.melFrames + t] = (logf(max(m, 1e-5)) - melMean) / melStd
            }
        }
        return out
    }
}

// MARK: - OpenANI-1 Motion Math (port of Uvi motion.ts)

enum OpenANIMotion {
    static let featureDim = 370
    static let boneCount = 61
    static let windowFrames = 12
    static let historyFrames = 4
    private static let degToRad: Float = Float.pi / 180.0

    struct EncodedState {
        var x: Float
        var z: Float
        var yaw: Float
        var history: [Float]   // 4 * 370 = 1480 standardized
        var anchor: [Float]    // 4
        var command: [Float]   // 5
        var anchorPose: OpenANIPoseFrame
    }

    @inline(__always)
    static func wrapAngle(_ v: Float) -> Float {
        atan2f(sinf(v), cosf(v))
    }

    @inline(__always)
    static func mulY(_ angle: Float, _ q: simd_quatf) -> simd_quatf {
        let c = cosf(angle * 0.5)
        let a = sinf(angle * 0.5)
        let w = q.real, x = q.imag.x, y = q.imag.y, z = q.imag.z
        return simd_normalize(simd_quatf(
            ix: c * x + a * z,
            iy: c * y + a * w,
            iz: c * z - a * x,
            r: c * w - a * y
        ))
    }

    @inline(__always)
    static func yawOf(_ q: simd_quatf) -> Float {
        let n = simd_normalize(q)
        let w = n.real, x = n.imag.x, y = n.imag.y, z = n.imag.z
        return atan2f(2 * (x * z + w * y), 1 - 2 * (x * x + y * y))
    }

    static func sixToQuat(_ v: [Float], offset i: Int) -> simd_quatf {
        var a = v[i], d = v[i + 1], g = v[i + 2]
        let n1 = sqrtf(a * a + d * d + g * g)
        if n1 > 1e-12 {
            a /= n1; d /= n1; g /= n1
        } else {
            a = 1; d = 0; g = 0
        }
        let u = v[i + 3], r = v[i + 4], t = v[i + 5]
        let dot = a * u + d * r + g * t
        var b = u - a * dot, e = r - d * dot, h = t - g * dot
        let n2 = sqrtf(b * b + e * e + h * h)
        if n2 > 1e-12 {
            b /= n2; e /= n2; h /= n2
        } else {
            b = 0; e = 1; h = 0
        }
        let c = d * h - g * e
        let k = g * b - a * h
        let m = a * e - d * b
        let trace = a + e + m

        let mx = max(max(a, e), max(m, trace))
        let q: simd_quatf
        if mx == a {
            q = simd_quatf(ix: 1 + a - e - m, iy: b + d, iz: c + g, r: h - k)
        } else if mx == e {
            q = simd_quatf(ix: b + d, iy: 1 - a + e - m, iz: k + h, r: c - g)
        } else if mx == m {
            q = simd_quatf(ix: c + g, iy: k + h, iz: 1 - a - e + m, r: d - b)
        } else {
            q = simd_quatf(ix: h - k, iy: c - g, iz: d - b, r: 1 + trace)
        }
        let len = simd_length(q.vector)
        return len > 1e-12 ? simd_normalize(q) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    }

    static func encode(frames: [OpenANIPoseFrame]) -> [Float] {
        var history = [Float](repeating: 0, count: historyFrames * featureDim)
        let startIdx = frames.count - historyFrames
        var prev = frames[startIdx]
        var heading: Float = 0

        for t in 0..<historyFrames {
            let pose = frames[startIdx + t]
            let i = featureDim * t
            let rootQ = simd_normalize(pose.rotations[0])
            let yaw = yawOf(rootQ)
            if t > 0 {
                let dx = 30.0 * (pose.rootPosition.x - prev.rootPosition.x)
                let dz = 30.0 * (pose.rootPosition.z - prev.rootPosition.z)
                history[i] = cosf(heading) * dx - sinf(heading) * dz
                history[i + 1] = sinf(heading) * dx + cosf(heading) * dz
                history[i + 2] = 30.0 * wrapAngle(yaw - heading)
            }
            history[i + 3] = pose.rootPosition.y
            for b in 0..<boneCount {
                let q = b == 0 ? mulY(-yaw, rootQ) : simd_normalize(pose.rotations[b])
                let w = q.real, x = q.imag.x, y = q.imag.y, z = q.imag.z
                let o = i + 4 + 6 * b
                history[o]     = 1 - 2 * (y * y + z * z)
                history[o + 1] = 2 * (x * y + w * z)
                history[o + 2] = 2 * (x * z - w * y)
                history[o + 3] = 2 * (x * y - w * z)
                history[o + 4] = 1 - 2 * (x * x + z * z)
                history[o + 5] = 2 * (y * z + w * x)
            }
            prev = pose
            heading = yaw
        }
        // Copy frame 1 velocity into frame 0 (matches Uvi history.copyWithin(0, 370, 373)).
        history[0] = history[370]
        history[1] = history[371]
        history[2] = history[372]
        return history
    }

    static func decodePose(features: [Float], offset i: Int, yaw: Float, x: Float = 0, z: Float = 0) -> OpenANIPoseFrame {
        var rots = [simd_quatf](repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: boneCount)
        for j in 0..<boneCount {
            let q = sixToQuat(features, offset: i + 4 + 6 * j)
            rots[j] = j == 0 ? mulY(yaw, q) : q
        }
        return OpenANIPoseFrame(rootPosition: SIMD3<Float>(x, features[i + 3], z), rotations: rots)
    }

    static func state(
        stats: OpenANIBodyStats,
        shown: [OpenANIPoseFrame],
        steering: inout OpenANISteering,
        speaking: Bool
    ) -> EncodedState {
        let rest = stats.flatRest
        let leash: Float = 0.03
        var x: Float = 0
        var z: Float = 0
        var yaw: Float = 0
        var start = rest

        if shown.count >= historyFrames {
            start = encode(frames: shown)
            let k: Float = speaking ? leash * 0.2 : max(leash, 0.05)
            for i in 0..<start.count {
                start[i] += k * (rest[i] - start[i])
            }
            let last = shown[shown.count - 1]
            x = last.rootPosition.x
            z = last.rootPosition.z
            yaw = yawOf(last.rotations[0])
        }

        var history = [Float](repeating: 0, count: start.count)
        for i in 0..<start.count {
            let idx = i % featureDim
            history[i] = (start[i] - stats.mean[idx]) / stats.std[idx]
        }

        let anchor: [Float] = [sinf(yaw), 1 - cosf(yaw), 3 * x, 3 * z]
        steering.walk = hypotf(x, z) > (steering.walk ? 0.595 : 0.7)
        steering.turn = abs(wrapAngle(-yaw)) > (steering.turn ? 15 : 25) * degToRad

        func move(_ v: Float) -> Float {
            steering.walk ? 2 * max(-0.5, min(0.5, v / 2.4)) : 0
        }
        let command: [Float] = [
            move(-x * cosf(yaw) + z * sinf(yaw)),
            move(-x * sinf(yaw) - z * cosf(yaw)),
            steering.turn ? 3 * max(-0.227, min(0.227, wrapAngle(-yaw) / 2.4)) : 0,
            steering.walk ? 1 : 0,
            steering.turn ? 1 : 0,
        ]
        let anchorPose = decodePose(features: start, offset: 3 * featureDim, yaw: yaw, x: x, z: z)
        return EncodedState(
            x: x, z: z, yaw: yaw,
            history: history,
            anchor: anchor,
            command: command,
            anchorPose: anchorPose
        )
    }

    static func decodeWindow(features: [Float], state: EncodedState) -> [OpenANIPoseFrame] {
        var x = state.x
        var z = state.z
        var yaw = state.yaw
        var spotX = x
        var spotZ = z
        var turn: Float = 0
        var frames: [OpenANIPoseFrame] = []
        frames.reserveCapacity(windowFrames)

        for fIdx in 0..<windowFrames {
            let i = fIdx * featureDim
            let dx = features[i] / 30.0
            let dz = features[i + 1] / 30.0
            let prevX = x
            let prevZ = z
            x += dx * cosf(yaw) + dz * sinf(yaw)
            z += -dx * sinf(yaw) + dz * cosf(yaw)
            yaw += features[i + 2] / 30.0

            var pose = decodePose(features: features, offset: i, yaw: yaw)
            // Uvi leash/tether correction accumulates across the 12-frame window.
            let sx = x - prevX
            let sz = z - prevZ
            spotX += sx * cosf(turn) + sz * sinf(turn)
            spotZ += -sx * sinf(turn) + sz * cosf(turn)

            let dist = hypotf(spotX, spotZ)
            if dist > 1.0 {
                let pull = (0.015 * (dist - 1.0)) / dist
                spotX *= (1 - pull)
                spotZ *= (1 - pull)
            }
            let pelvis = pose.rotations[0]
            let off = wrapAngle(yawOf(pelvis) + turn)
            if abs(off) > 35.0 * degToRad {
                let sgn: Float = off >= 0 ? 1 : -1
                turn -= 0.02 * sgn * (abs(off) - 35.0 * degToRad)
            }
            pose.rootPosition = SIMD3<Float>(spotX, features[i + 3], spotZ)
            pose.rotations[0] = mulY(turn, pelvis)
            frames.append(pose)
        }
        return frames
    }
}

// MARK: - Core ML Runtime (fp32, CPU-only, 4-step Euler + CFG)

final class OpenANICoreMLRuntime: @unchecked Sendable {
    let stats: OpenANIBodyStats
    let melConditioner: OpenANIMelConditioner?

    private let bodyModel: MLModel
    private let decoderModel: MLModel
    private let bodyOutName: String
    private let decoderOutName: String
    private let blankMel: [Float]
    private let garment: [Float]

    private var history: [OpenANIPoseFrame] = []
    private var steering = OpenANISteering()

    static func locateResourceDirectory() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("OpenANI", isDirectory: true))
            candidates.append(res.appendingPathComponent("vera-city/openani", isDirectory: true))
        }
        candidates.append(URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("openani-coreml-check", isDirectory: true))

        for dir in candidates {
            let hasStats = fm.fileExists(atPath: dir.appendingPathComponent("body.json").path)
            let hasBody = fm.fileExists(atPath: dir.appendingPathComponent("body.mlmodelc").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("body_greater_rewritten_trace_fp32.mlpackage").path)
            let hasDec = fm.fileExists(atPath: dir.appendingPathComponent("decoder.mlmodelc").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("decoder_trace_fp32.mlpackage").path)
            if hasStats && hasBody && hasDec {
                return dir
            }
        }
        return nil
    }

    init(directory: URL) throws {
        let statsURL = directory.appendingPathComponent("body.json")
        let statsData = try Data(contentsOf: statsURL)
        let decodedStats = try JSONDecoder().decode(OpenANIBodyStats.self, from: statsData)
        self.stats = decodedStats

        let melURL = directory.appendingPathComponent("mel.f32")
        self.melConditioner = OpenANIMelConditioner(melBankURL: melURL, stats: decodedStats)

        // Critical: CPU-only avoids ANE/GPU fp16 cast NaNs and runs faster on Apple Silicon.
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly

        let bodyURL = try Self.resolveCompiledModel(
            in: directory,
            compiledName: "body.mlmodelc",
            packageName: "body_greater_rewritten_trace_fp32.mlpackage"
        )
        let decoderURL = try Self.resolveCompiledModel(
            in: directory,
            compiledName: "decoder.mlmodelc",
            packageName: "decoder_trace_fp32.mlpackage"
        )

        self.bodyModel = try MLModel(contentsOf: bodyURL, configuration: cfg)
        self.decoderModel = try MLModel(contentsOf: decoderURL, configuration: cfg)
        guard let bOut = bodyModel.modelDescription.outputDescriptionsByName.keys.first,
              let dOut = decoderModel.modelDescription.outputDescriptionsByName.keys.first else {
            throw NSError(domain: "OpenANI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing Core ML output description"])
        }
        self.bodyOutName = bOut
        self.decoderOutName = dOut
        self.blankMel = [Float](repeating: 0, count: 80 * 72)
        self.garment = [Float](repeating: 0, count: 162)
    }

    private static func resolveCompiledModel(in dir: URL, compiledName: String, packageName: String) throws -> URL {
        let fm = FileManager.default
        let precompiled = dir.appendingPathComponent(compiledName)
        if fm.fileExists(atPath: precompiled.path) {
            return precompiled
        }
        let pkg = dir.appendingPathComponent(packageName)
        let cacheDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("VeraCity/OpenANI", isDirectory: true)
        if let cacheDir {
            try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            let cached = cacheDir.appendingPathComponent(compiledName)
            if fm.fileExists(atPath: cached.path) {
                return cached
            }
            let tmp = try MLModel.compileModel(at: pkg)
            try? fm.removeItem(at: cached)
            try fm.copyItem(at: tmp, to: cached)
            try? fm.removeItem(at: tmp)
            return cached
        }
        return try MLModel.compileModel(at: pkg)
    }

    func resetHistory() {
        history.removeAll()
        steering = OpenANISteering()
        melConditioner?.reset()
    }

    /// Generates one 12-frame (0.4 s at 30 fps) window via 4-step Euler flow matching + CFG.
    func generateWindow(
        speaking: Bool,
        gestureID: Int32 = 0,
        cue: (Float, Float) = (0, 0),
        styleID: Int32 = 18
    ) throws -> [OpenANIPoseFrame] {
        let cond = melConditioner?.condition(speaking: speaking) ?? OpenANICondition(
            mel: [Float](repeating: (logf(1e-5) - stats.mel_mean) / stats.mel_std, count: 80 * 72),
            turn: speaking ? 0 : 2,
            remaining: [speaking ? 1.0 : -0.5, 1.0],
            speaking: speaking
        )
        let st = OpenANIMotion.state(
            stats: stats,
            shown: history,
            steering: &steering,
            speaking: cond.speaking
        )

        var flow = Self.gaussianNoise(count: 192)
        let useCFG = cond.speaking || gestureID != 0

        for step in 0..<4 {
            let tVal = Float(step) * 0.25
            var v = try runBody(
                x: flow, t: tVal,
                mel: cond.mel, turn: cond.turn, remaining: cond.remaining,
                history: st.history, anchor: st.anchor, command: st.command,
                style: styleID, gesture: gestureID, cue: [cue.0, cue.1]
            )
            if useCFG {
                let baseAudio = try runBody(
                    x: flow, t: tVal,
                    mel: blankMel, turn: cond.turn, remaining: cond.remaining,
                    history: st.history, anchor: st.anchor, command: st.command,
                    style: styleID, gesture: 0, cue: [0, 0]
                )
                Self.guide(&v, baseline: baseAudio)

                let baseStyle = try runBody(
                    x: flow, t: tVal,
                    mel: cond.mel, turn: cond.turn, remaining: cond.remaining,
                    history: st.history, anchor: st.anchor, command: st.command,
                    style: Int32(stats.null_style), gesture: gestureID, cue: [cue.0, cue.1]
                )
                Self.guide(&v, baseline: baseStyle)
            }
            for j in 0..<192 {
                flow[j] += v[j] * 0.25
            }
        }

        var latent = [Float](repeating: 0, count: 192)
        for j in 0..<192 { latent[j] = flow[j] * stats.latent_std }

        let decoded = try runDecoder(history: st.history, latent: latent)
        var features = [Float](repeating: 0, count: decoded.count)
        for i in 0..<decoded.count {
            let idx = i % OpenANIMotion.featureDim
            features[i] = decoded[i] * stats.std[idx] + stats.mean[idx]
        }

        let poses = OpenANIMotion.decodeWindow(features: features, state: st)
        guard poses.allSatisfy({ $0.isFinite }) else {
            throw NSError(domain: "OpenANI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Non-finite OpenANI pose output"])
        }
        history = Array(poses.suffix(OpenANIMotion.historyFrames))
        return poses
    }

    private static func guide(_ v: inout [Float], baseline: [Float]) {
        for j in 0..<v.count {
            v[j] = baseline[j] + 1.5 * (v[j] - baseline[j])
        }
    }

    private static func gaussianNoise(count: Int) -> [Float] {
        var z = [Float](repeating: 0, count: count)
        var i = 0
        while i < count {
            let u1 = max(1e-7, Float.random(in: 0..<1))
            let u2 = Float.random(in: 0..<1)
            let radius = sqrtf(-2.0 * logf(u1))
            let angle = 2.0 * Float.pi * u2
            z[i] = radius * cosf(angle)
            if i + 1 < count { z[i + 1] = radius * sinf(angle) }
            i += 2
        }
        return z
    }

    private static func makeFloatArray(_ values: [Float], shape: [NSNumber]) throws -> MLMultiArray {
        let arr = try MLMultiArray(shape: shape, dataType: .float32)
        let ptr = arr.dataPointer.assumingMemoryBound(to: Float.self)
        values.withUnsafeBufferPointer { src in
            ptr.update(from: src.baseAddress!, count: values.count)
        }
        return arr
    }

    private static func makeInt32Array(_ value: Int32) throws -> MLMultiArray {
        let arr = try MLMultiArray(shape: [1], dataType: .int32)
        arr.dataPointer.assumingMemoryBound(to: Int32.self)[0] = value
        return arr
    }

    private static func readFloatArray(_ arr: MLMultiArray) -> [Float] {
        let count = arr.count
        let ptr = arr.dataPointer.assumingMemoryBound(to: Float.self)
        return Array(UnsafeBufferPointer(start: ptr, count: count))
    }

    private func runBody(
        x: [Float], t: Float,
        mel: [Float], turn: Int32, remaining: [Float],
        history: [Float], anchor: [Float], command: [Float],
        style: Int32, gesture: Int32, cue: [Float]
    ) throws -> [Float] {
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "x": MLFeatureValue(multiArray: try Self.makeFloatArray(x, shape: [1, 6, 32])),
            "t": MLFeatureValue(multiArray: try Self.makeFloatArray([t], shape: [1])),
            "mel": MLFeatureValue(multiArray: try Self.makeFloatArray(mel, shape: [1, 80, 72])),
            "turn": MLFeatureValue(multiArray: try Self.makeInt32Array(turn)),
            "remaining": MLFeatureValue(multiArray: try Self.makeFloatArray(remaining, shape: [1, 2])),
            "history": MLFeatureValue(multiArray: try Self.makeFloatArray(history, shape: [1, 4, 370])),
            "anchor": MLFeatureValue(multiArray: try Self.makeFloatArray(anchor, shape: [1, 4])),
            "command": MLFeatureValue(multiArray: try Self.makeFloatArray(command, shape: [1, 5])),
            "style": MLFeatureValue(multiArray: try Self.makeInt32Array(style)),
            "gesture": MLFeatureValue(multiArray: try Self.makeInt32Array(gesture)),
            "cue": MLFeatureValue(multiArray: try Self.makeFloatArray(cue, shape: [1, 2])),
            "garment": MLFeatureValue(multiArray: try Self.makeFloatArray(garment, shape: [1, 162])),
        ])
        let out = try bodyModel.prediction(from: provider)
        guard let arr = out.featureValue(for: bodyOutName)?.multiArrayValue else {
            throw NSError(domain: "OpenANI", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing body output"])
        }
        return Self.readFloatArray(arr)
    }

    private func runDecoder(history: [Float], latent: [Float]) throws -> [Float] {
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "history": MLFeatureValue(multiArray: try Self.makeFloatArray(history, shape: [1, 4, 370])),
            "latent": MLFeatureValue(multiArray: try Self.makeFloatArray(latent, shape: [1, 6, 32])),
        ])
        let out = try decoderModel.prediction(from: provider)
        guard let arr = out.featureValue(for: decoderOutName)?.multiArrayValue else {
            throw NSError(domain: "OpenANI", code: 4, userInfo: [NSLocalizedDescriptionKey: "Missing decoder output"])
        }
        return Self.readFloatArray(arr)
    }
}
