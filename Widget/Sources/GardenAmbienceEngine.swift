import AVFoundation
import Foundation

/// Lightweight procedural rain, breeze, and birds/crickets. No audio files.
final class GardenAmbienceEngine {
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private var started = false
    private var rain: Float = 0
    private var breeze: Float = 0
    private var wildlife: Float = 0
    private var nightWildlife = false
    private var phase: Double = 0
    private var pink: [Float] = [0, 0, 0, 0, 0, 0, 0]
    private var wind = Float(0)
    private var chirpWait = 0
    private var chirpLeft = 0
    private var chirpPhase = 0.0
    private var purrLeft = 0
    private let lock = NSLock()

    func apply(_ mix: GardenAmbience, hour: Double, evenLight: Bool) {
        lock.lock()
        rain = Float(mix.rain)
        breeze = Float(mix.breeze)
        wildlife = Float(mix.wildlife)
        nightWildlife = GardenAmbience.wildlifeIsNight(hour: hour, evenLight: evenLight)
        lock.unlock()
        if mix.isSilent && purrLeft == 0 {
            stopIfIdle()
        } else {
            startIfNeeded()
        }
    }

    func playPurr() {
        lock.lock()
        purrLeft = 22_050
        lock.unlock()
        startIfNeeded()
    }

    func stop() {
        engine.stop()
        started = false
    }

    private func startIfNeeded() {
        guard !started else { return }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let node = AVAudioSourceNode { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            self?.render(frameCount: Int(frameCount), audioBufferList: audioBufferList)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0.85
        source = node
        do {
            try engine.start()
            started = true
        } catch {
            started = false
        }
    }

    private func stopIfIdle() {
        lock.lock()
        let silent = rain <= 0.001 && breeze <= 0.001 && wildlife <= 0.001 && purrLeft == 0
        lock.unlock()
        if silent { stop() }
    }

    private func render(frameCount: Int, audioBufferList: UnsafeMutablePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard let buffer = abl.first, let data = buffer.mData else { return }
        let samples = data.assumingMemoryBound(to: Float.self)
        lock.lock()
        let rainGain = rain
        let breezeGain = breeze
        let wildlifeGain = wildlife
        let night = nightWildlife
        lock.unlock()

        for i in 0..<frameCount {
            let white = Float.random(in: -1...1)
            pink[0] = 0.99886 * pink[0] + white * 0.0555179
            pink[1] = 0.99332 * pink[1] + white * 0.0750759
            pink[2] = 0.96900 * pink[2] + white * 0.1538520
            pink[3] = 0.86650 * pink[3] + white * 0.3104856
            pink[4] = 0.55000 * pink[4] + white * 0.5329522
            pink[5] = -0.7616 * pink[5] - white * 0.0168980
            let pinkSample = (pink[0] + pink[1] + pink[2] + pink[3] + pink[4] + pink[5] + pink[6] + white * 0.5362) * 0.11
            pink[6] = white * 0.115926
            let rainSample = pinkSample * rainGain * 0.55

            wind = wind * 0.995 + white * 0.02
            let swell = Float(0.55 + 0.45 * sin(phase * 0.35))
            let breezeSample = wind * swell * breezeGain * 0.42

            var wild: Float = 0
            if wildlifeGain > 0.001 {
                if chirpLeft <= 0 {
                    chirpWait -= 1
                    if chirpWait <= 0 {
                        chirpLeft = night ? 1800 : 900
                        chirpWait = night ? 9000 : 14_000
                        chirpPhase = 0
                    }
                } else {
                    let freq = night ? 4200.0 : (1800.0 + 700.0 * sin(chirpPhase * 0.02))
                    wild = Float(sin(chirpPhase)) * wildlifeGain * (night ? 0.045 : 0.06)
                    chirpPhase += 2 * Double.pi * freq / 44_100
                    chirpLeft -= 1
                }
            }

            var purr: Float = 0
            if purrLeft > 0 {
                purr = Float(sin(phase * 2 * Double.pi * 28 / 44_100 * 80)) * 0.08
                    * Float(min(1, Double(purrLeft) / 4000))
                purrLeft -= 1
            }

            samples[i] = max(-1, min(1, rainSample + breezeSample + wild + purr))
            phase += 1
        }
        if rainGain <= 0.001 && breezeGain <= 0.001 && wildlifeGain <= 0.001 && purrLeft == 0 {
            DispatchQueue.main.async { [weak self] in self?.stopIfIdle() }
        }
    }
}
