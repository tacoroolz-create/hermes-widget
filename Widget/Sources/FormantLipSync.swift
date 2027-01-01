// FormantLipSync.swift
//
// Pure-Swift port of Uvi's formant-based lip-sync analyzer and area-integrating
// mono resampler.
//
// Original algorithm and implementation:
//   https://github.com/uviapp/uvi (src/main/speech/formants.ts, samples.ts)
//   Licensed under the MIT License.
//
// Algorithm summary:
//   - Mono 8 kHz PCM via exact area-integrating streaming resampler
//   - 240-sample Hann window (30 ms), 160-sample hop (20 ms / 50 Hz)
//   - Pre-emphasis (0.94), 10th-order LPC via Levinson-Durbin recursion
//   - 65-bin spectral envelope (180 + 45*i Hz)
//   - F1 peak in [225, 935] Hz, F2 peak in [max(720, F1 + 170), 2950] Hz
//   - Gaussian log-distance weights against vowel anchors A, I, U, E, O
//     (sigma_low = 0.24, sigma_high = 0.21), normalized and scaled by RMS gain.

import AVFoundation
import Foundation

/// Five VRoid vowel mouth weights (A, I, U, E, O) in [0, 1].
struct FormantWeights: Equatable, Sendable {
    var a: Float
    var i: Float
    var u: Float
    var e: Float
    var o: Float

    static let zero = FormantWeights(a: 0, i: 0, u: 0, e: 0, o: 0)

    var maxWeight: Float {
        max(a, max(i, max(u, max(e, o))))
    }

    var blendShapeWeights: [String: Float] {
        [
            "Fcl_MTH_A": a,
            "Fcl_MTH_I": i,
            "Fcl_MTH_U": u,
            "Fcl_MTH_E": e,
            "Fcl_MTH_O": o,
        ]
    }
}

/// Streaming mono resampler (exact port of Uvi's SpeechSamples).
/// Integrates over output sample area with integer phase arithmetic so
/// arbitrary buffer chunking never accumulates rounding drift.
final class SpeechResampler {
    let targetRate: Int
    private var phase: Int = 0
    private var area: Double = 0
    private var sourceRate: Int = 0

    init(targetRate: Int = FormantAnalyzer.sampleRate) {
        self.targetRate = max(1, targetRate)
    }

    func push(_ input: [Float], sampleRate: Int) -> [Float] {
        guard sampleRate > 0, !input.isEmpty else { return [] }
        if sourceRate != 0 && sampleRate != sourceRate {
            phase = Int((Double(phase * sampleRate) / Double(sourceRate)).rounded())
            area *= Double(sampleRate) / Double(sourceRate)
        }
        sourceRate = sampleRate
        if sampleRate == targetRate && phase == 0 {
            return input
        }
        let outCount = (input.count * targetRate + phase) / sampleRate
        var out = [Float]()
        out.reserveCapacity(outCount)
        let invRate = 1.0 / Double(sampleRate)
        for sample in input {
            let s = Double(sample)
            var left = targetRate
            while left > 0 {
                let take = min(left, sampleRate - phase)
                area += s * Double(take)
                phase += take
                left -= take
                if phase == sampleRate {
                    out.append(Float(area * invRate))
                    area = 0
                    phase = 0
                }
            }
        }
        return out
    }

    func finish() -> [Float] {
        defer { reset() }
        guard phase > 0 else { return [] }
        return [Float(area / Double(phase))]
    }

    func reset() {
        phase = 0
        area = 0
        sourceRate = 0
    }
}

/// 50 Hz LPC formant vowel analyzer (exact port of Uvi's Formants).
final class FormantAnalyzer {
    static let sampleRate = 8000
    static let windowSize = 240
    static let hopSize = 160
    static let lpcOrder = 10
    static let binCount = 65

    // Vowel anchors [F1, F2] in Hz: A, I, U, E, O
    static let anchors: [(Double, Double)] = [
        (760, 1380),
        (300, 2350),
        (360, 880),
        (500, 2050),
        (525, 1030),
    ]

    private let hann: [Float]
    private let cosTable: [Float]
    private let sinTable: [Float]
    private var signal: [Float]
    private var r: [Float]
    private var lpc: [Float]
    private var prev: [Float]
    private var env: [Float]
    private var window: [Float]
    private var filled: Int

    init() {
        let size = Self.windowSize
        let order = Self.lpcOrder
        let bins = Self.binCount

        var hann = [Float](repeating: 0, count: size)
        for i in 0..<size {
            hann[i] = Float(0.5 - 0.5 * cos((2.0 * Double.pi * Double(i)) / Double(size - 1)))
        }
        self.hann = hann

        var cosTable = [Float](repeating: 0, count: bins * (order + 1))
        var sinTable = [Float](repeating: 0, count: bins * (order + 1))
        var k = 0
        for i in 0..<bins {
            let freq = Double(180 + 45 * i)
            for j in 0...order {
                let angle = (2.0 * Double.pi * freq * Double(j)) / Double(Self.sampleRate)
                cosTable[k] = Float(cos(angle))
                sinTable[k] = Float(sin(angle))
                k += 1
            }
        }
        self.cosTable = cosTable
        self.sinTable = sinTable

        self.signal = [Float](repeating: 0, count: size)
        self.r = [Float](repeating: 0, count: order + 1)
        self.lpc = [Float](repeating: 0, count: order + 1)
        self.prev = [Float](repeating: 0, count: order + 1)
        self.env = [Float](repeating: 0, count: bins)
        self.window = [Float](repeating: 0, count: size)
        self.filled = size / 2
    }

    func push(_ samples: [Float], emit: (FormantWeights) -> Void) {
        let size = Self.windowSize
        let hop = Self.hopSize
        var offset = 0
        while offset < samples.count {
            let n = min(size - filled, samples.count - offset)
            for i in 0..<n {
                window[filled + i] = samples[offset + i]
            }
            offset += n
            filled += n
            if filled == size {
                emit(analyze())
                let keep = size - hop
                for i in 0..<keep {
                    window[i] = window[i + hop]
                }
                filled -= hop
            }
        }
    }

    func finish(emit: (FormantWeights) -> Void) {
        let size = Self.windowSize
        if filled > size / 2 {
            for i in filled..<size {
                window[i] = 0
            }
            emit(analyze())
        }
        reset()
    }

    func reset() {
        filled = Self.windowSize / 2
        for i in 0..<window.count {
            window[i] = 0
        }
    }

    private func analyze() -> FormantWeights {
        let size = Self.windowSize
        let order = Self.lpcOrder
        let bins = Self.binCount

        var power: Double = 0
        var last: Float = 0
        for i in 0..<size {
            let x = window[i]
            let h = hann[i]
            power += Double(x) * Double(x) * Double(h)
            signal[i] = (x - 0.94 * last) * h
            last = x
        }

        let rms = sqrt(power / Double(size / 2))
        let gain = Float(min(1.0, sqrt(max(0.0, rms - 0.0025) * 8.0)))
        if gain == 0 {
            return .zero
        }

        // Autocorrelation and Levinson-Durbin recursion with reflection clamping.
        for lag in 0...order {
            var sum: Float = 0
            for i in lag..<size {
                sum += signal[i] * signal[i - lag]
            }
            r[lag] = sum
        }

        lpc[0] = 1
        var error = Double(r[0]) * 1.001 + 1e-10
        for i in 1...order {
            var sum = Double(r[i])
            if i > 1 {
                for j in 1..<i {
                    sum += Double(lpc[j]) * Double(r[i - j])
                }
            }
            let k = max(-0.98, min(0.98, -sum / error))
            prev = lpc
            if i > 1 {
                for j in 1..<i {
                    lpc[j] = Float(Double(prev[j]) + k * Double(prev[i - j]))
                }
            }
            lpc[i] = Float(k)
            error = max(error * (1.0 - k * k), 1e-10)
        }

        var idx = 0
        for i in 0..<bins {
            var re: Float = 0
            var im: Float = 0
            for j in 0...order {
                re += lpc[j] * cosTable[idx]
                im += lpc[j] * sinTable[idx]
                idx += 1
            }
            env[i] = 1.0 / (re * re + im * im + 1e-8)
        }

        let f1 = peak(lo: 225, hi: 935)
        let f2 = peak(lo: max(720, f1 + 170), hi: 2950)

        var raw = [Double](repeating: 0, count: 5)
        var total: Double = 0
        for i in 0..<5 {
            let low = log(f1 / Self.anchors[i].0) / 0.24
            let high = log(f2 / Self.anchors[i].1) / 0.21
            let w = exp(-0.5 * (low * low + high * high))
            raw[i] = w
            total += w
        }
        let scale = Double(gain) / max(total, 1e-12)
        return FormantWeights(
            a: Float(raw[0] * scale),
            i: Float(raw[1] * scale),
            u: Float(raw[2] * scale),
            e: Float(raw[3] * scale),
            o: Float(raw[4] * scale)
        )
    }

    private func peak(lo: Double, hi: Double) -> Double {
        let first = max(1, Int(ceil((lo - 180.0) / 45.0)))
        let last = min(Self.binCount - 2, Int(floor((hi - 180.0) / 45.0)))
        guard first <= last else { return lo }

        var best = first
        var highest: Float = 0
        for i in first...last {
            if env[i] >= env[best] { best = i }
            if env[i] >= env[i - 1] && env[i] >= env[i + 1] {
                highest = max(highest, env[i])
            }
        }
        for i in first...last {
            if env[i] >= highest * 0.1 && env[i] >= env[i - 1] && env[i] >= env[i + 1] {
                return 180.0 + 45.0 * Double(i)
            }
        }
        return 180.0 + 45.0 * Double(best)
    }
}

/// Thread-safe streaming bridge from AVAudioPCMBuffer (any sample rate / channel count)
/// to 50 Hz FormantWeights frames.
final class FormantLipSync {
    private let lock = NSLock()
    private let resampler = SpeechResampler(targetRate: FormantAnalyzer.sampleRate)
    private let analyzer = FormantAnalyzer()

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        resampler.reset()
        analyzer.reset()
    }

    func process(samples: [Float], sampleRate: Int) -> FormantWeights? {
        lock.lock()
        defer { lock.unlock() }
        let resampled = resampler.push(samples, sampleRate: sampleRate)
        guard !resampled.isEmpty else { return nil }
        var latest: FormantWeights?
        analyzer.push(resampled) { frame in
            latest = frame
        }
        return latest
    }

    func process(buffer: AVAudioPCMBuffer) -> FormantWeights? {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return nil }
        let channels = max(1, Int(buffer.format.channelCount))
        let rate = Int(buffer.format.sampleRate.rounded())
        guard rate > 0 else { return nil }

        var mono = [Float](repeating: 0, count: frames)
        if let floatData = buffer.floatChannelData {
            if channels == 1 {
                let src = floatData[0]
                for i in 0..<frames { mono[i] = src[i] }
            } else {
                let inv = 1.0 / Float(channels)
                for i in 0..<frames {
                    var sum: Float = 0
                    for ch in 0..<channels { sum += floatData[ch][i] }
                    mono[i] = sum * inv
                }
            }
        } else if let int16Data = buffer.int16ChannelData {
            let scale = 1.0 / (32768.0 * Float(channels))
            for i in 0..<frames {
                var sum: Float = 0
                for ch in 0..<channels { sum += Float(int16Data[ch][i]) }
                mono[i] = sum * scale
            }
        } else {
            return nil
        }

        return process(samples: mono, sampleRate: rate)
    }

    func finish() -> FormantWeights? {
        lock.lock()
        defer { lock.unlock() }
        var latest: FormantWeights?
        let tail = resampler.finish()
        if !tail.isEmpty {
            analyzer.push(tail) { latest = $0 }
        }
        analyzer.finish { latest = $0 }
        return latest
    }
}
