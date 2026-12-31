import AppKit
import SceneKit

/// Drives the garden sun, fill, sky, lanterns and radio dial from the Mac clock
/// or from a hamburger-menu override.
final class GardenLightingController {
    static let modeKey = "veraCity.lighting.mode"
    static let evenLightKey = "veraCity.lighting.evenLight"

    private(set) var mode: GardenLighting.Mode = .auto
    private(set) var evenLight = false
    private(set) var timeOfDay = GardenTimeOfDay()
    private(set) var indoor = false
    private let sunNode = SCNNode()
    private let ambientNode = SCNNode()
    private let lanternNode = SCNNode()
    private let radioGlowNode = SCNNode()
    private let indoorRimNode = SCNNode()
    private let indoorFillNode = SCNNode()
    private weak var lanternGlass: SCNNode?
    private var lampNodes: [SCNNode] = []
    private var lampGlasses: [SCNNode] = []
    private weak var scene: SCNScene?
    private weak var camera: SCNCamera?
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var musicPlaying = false
    var onSample: ((GardenLighting.Sample, Bool) -> Void)?

    func attach(to scene: SCNScene, radioPosition: GardenVec3, camera: SCNCamera? = nil) {
        self.scene = scene
        self.camera = camera
        let sun = SCNLight()
        sun.type = .directional
        sun.castsShadow = false
        sun.shadowMode = .deferred
        sun.shadowSampleCount = 8
        sun.shadowRadius = 4
        sunNode.light = sun
        sunNode.name = "GardenSun"
        scene.rootNode.addChildNode(sunNode)

        let amb = SCNLight()
        amb.type = .ambient
        ambientNode.light = amb
        ambientNode.name = "GardenAmbient"
        scene.rootNode.addChildNode(ambientNode)

        configureWarmOmni(lanternNode, name: "TrellisLanternLight",
                          start: CGFloat(GardenLighting.lanternAttenuationStart),
                          end: CGFloat(GardenLighting.lanternAttenuationEnd),
                          exponent: CGFloat(GardenLighting.attenuationFalloffExponent))
        lanternNode.position = SCNVector3(0.0, -0.30, 0.0)

        let radio = SCNLight()
        radio.type = .omni
        radio.color = NSColor(srgbRed: 1.0, green: 0.72, blue: 0.32, alpha: 1)
        radio.intensity = 0
        radio.attenuationEndDistance = 1.6
        radioGlowNode.light = radio
        radioGlowNode.position = SCNVector3(radioPosition.x, radioPosition.y + 0.04, radioPosition.z + 0.06)
        radioGlowNode.name = "RadioDialGlow"
        scene.rootNode.addChildNode(radioGlowNode)

        let rim = SCNLight()
        rim.type = .directional
        rim.color = NSColor(srgbRed: 0.42, green: 0.82, blue: 0.95, alpha: 1)
        rim.intensity = 0
        indoorRimNode.light = rim
        indoorRimNode.eulerAngles = SCNVector3(-0.35, 2.4, 0)
        indoorRimNode.name = "ApartmentRim"
        scene.rootNode.addChildNode(indoorRimNode)

        let fill = SCNLight()
        fill.type = .omni
        fill.color = NSColor(srgbRed: 1.0, green: 0.82, blue: 0.62, alpha: 1)
        fill.intensity = 0
        fill.attenuationEndDistance = 7.5
        indoorFillNode.light = fill
        indoorFillNode.position = SCNVector3(-0.4, 2.4, 0.2)
        indoorFillNode.name = "ApartmentFill"
        scene.rootNode.addChildNode(indoorFillNode)

        restorePreferences()
        apply(animated: false)
        startClock()
    }

    func setMode(_ mode: GardenLighting.Mode) {
        self.mode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
        apply(animated: true)
    }

    func setEvenLight(_ on: Bool) {
        evenLight = on
        UserDefaults.standard.set(on, forKey: Self.evenLightKey)
        apply(animated: true)
    }

    func setIndoor(_ on: Bool) {
        indoor = on
        apply(animated: true)
    }

    func setLiveClock(_ on: Bool) {
        timeOfDay.setLiveClock(on)
        if on { mode = .auto }
        persistTimeOfDay()
        apply(animated: true)
    }

    func scrubHour(_ hour: Double) {
        timeOfDay.scrub(hour)
        mode = .auto
        persistTimeOfDay()
        apply(animated: true)
    }

    var resolvedHour: Double { timeOfDay.resolvedHour() }

    var timeLabel: String { timeOfDay.label() }

    func toggleEvenLight() {
        setEvenLight(!evenLight)
    }

    private func restorePreferences() {
        if let raw = UserDefaults.standard.string(forKey: Self.modeKey),
           let saved = GardenLighting.Mode(rawValue: raw) {
            mode = saved
        }
        evenLight = UserDefaults.standard.bool(forKey: Self.evenLightKey)
        if UserDefaults.standard.object(forKey: GardenTimeOfDay.liveClockKey) != nil {
            timeOfDay.liveClock = UserDefaults.standard.bool(forKey: GardenTimeOfDay.liveClockKey)
        } else {
            timeOfDay.liveClock = true
        }
        if UserDefaults.standard.object(forKey: GardenTimeOfDay.sliderHourKey) != nil {
            timeOfDay.sliderHour = GardenTimeOfDay.clampHour(
                UserDefaults.standard.double(forKey: GardenTimeOfDay.sliderHourKey))
        }
    }

    private func persistTimeOfDay() {
        UserDefaults.standard.set(timeOfDay.liveClock, forKey: GardenTimeOfDay.liveClockKey)
        UserDefaults.standard.set(timeOfDay.sliderHour, forKey: GardenTimeOfDay.sliderHourKey)
        UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
    }

    /// Parent the warm omni to the lantern itself at `bulb_offset`, so the
    /// light cannot drift to the middle of the stage.
    func attachTrellisLantern(to lantern: SCNNode, bulbOffset: SCNVector3, glass: SCNNode?) {
        lanternNode.removeFromParentNode()
        lanternNode.position = bulbOffset
        lantern.addChildNode(lanternNode)
        lanternGlass = glass
        apply(animated: false)
    }

    func resetOutdoorLights() {
        lampNodes.removeAll()
        lampGlasses.removeAll()
        lanternGlass = nil
        lanternNode.light?.intensity = 0
    }

    func attachLamppost(to post: SCNNode, bulbOffset: SCNVector3, glass: SCNNode?) {
        let light = SCNNode()
        configureWarmOmni(light, name: "GardenLampLight",
                          start: CGFloat(GardenLighting.lanternAttenuationStart),
                          end: CGFloat(GardenLighting.lampAttenuationEnd),
                          exponent: CGFloat(GardenLighting.attenuationFalloffExponent))
        light.position = bulbOffset
        post.addChildNode(light)
        lampNodes.append(light)
        if let glass { lampGlasses.append(glass) }
        apply(animated: false)
    }

    var lanternWorldPosition: SCNVector3 {
        lanternNode.worldPosition
    }

    var lampWorldPositions: [SCNVector3] {
        lampNodes.map(\.worldPosition)
    }

    func setMusicPlaying(_ playing: Bool) {
        musicPlaying = playing
        applyRadioGlow(animated: true)
    }

    func startClock() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            guard let self, self.timeOfDay.liveClock, self.mode == .auto else { return }
            self.apply(animated: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.apply(animated: true)
            }
        }
    }

    func stopClock() {
        timer?.invalidate()
        timer = nil
    }

    func apply(animated: Bool) {
        let hourValue = resolvedHour
        var sample = GardenLighting.sample(hourValue: hourValue, mode: mode, evenLight: evenLight)
        if indoor {
            sample = GardenLighting.indoorSample(from: sample, evenLight: evenLight)
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.8 : 0
        sunNode.light?.color = color(sample.sunColor)
        sunNode.light?.intensity = CGFloat(sample.sunIntensity)
        sunNode.light?.castsShadow = sample.period != .night && !evenLight
        let elev = CGFloat(sample.sunElevation) * .pi / 180
        let azim = CGFloat(sample.sunAzimuth) * .pi / 180
        sunNode.eulerAngles = SCNVector3(-elev, azim, 0)
        ambientNode.light?.color = color(sample.ambientColor)
        ambientNode.light?.intensity = CGFloat(sample.ambientIntensity)
        scene?.background.contents = color(sample.sky)
        scene?.lightingEnvironment.contents = color(sample.sky)
        scene?.lightingEnvironment.intensity = CGFloat(sample.environmentIntensity)
        scene?.fogColor = color(sample.sky)
        scene?.fogDensityExponent = 1.1
        scene?.fogStartDistance = CGFloat(GardenTimeOfDay.fogStart(hour: hourValue, evenLight: evenLight))
        scene?.fogEndDistance = CGFloat(GardenTimeOfDay.fogEnd(hour: hourValue, evenLight: evenLight))
        _ = GardenTimeOfDay.fogDensity(hour: hourValue, evenLight: evenLight)
        let lanternGlow = (evenLight || indoor) ? 0 : sample.lanternIntensity
        let lampGlow = (evenLight || indoor) ? 0 : sample.lampIntensity
        indoorRimNode.light?.intensity = indoor ? CGFloat(evenLight ? 280 : 220) : 0
        indoorFillNode.light?.intensity = indoor ? CGFloat(evenLight ? 260 : (sample.period == .night ? 180 : 210)) : 0
        lanternNode.light?.intensity = CGFloat(lanternGlow)
        for lamp in lampNodes {
            lamp.light?.intensity = CGFloat(lampGlow)
        }
        let emission = (evenLight || indoor) ? 0 : sample.lanternEmission
        paintGlass(lanternGlass, emission: emission)
        for glass in lampGlasses {
            paintGlass(glass, emission: emission)
        }
        applyCameraTone(sample)
        SCNTransaction.commit()
        applyRadioGlow(animated: animated, sample: sample)
        onSample?(sample, evenLight)
    }

    private func applyCameraTone(_ sample: GardenLighting.Sample) {
        guard let camera else { return }
        camera.wantsHDR = GardenLighting.wantsHDR
        camera.wantsExposureAdaptation = GardenLighting.wantsExposureAdaptation
        camera.exposureOffset = CGFloat(sample.exposureOffset)
        camera.bloomIntensity = CGFloat(sample.bloomIntensity)
        camera.bloomThreshold = CGFloat(sample.bloomThreshold)
        camera.minimumExposure = -1
        camera.maximumExposure = 1
    }

    private func configureWarmOmni(_ node: SCNNode, name: String,
                                   start: CGFloat, end: CGFloat, exponent: CGFloat) {
        let light = SCNLight()
        light.type = .omni
        light.color = NSColor(srgbRed: 1.0, green: 0.65, blue: 0.30, alpha: 1)
        light.intensity = 0
        light.attenuationStartDistance = start
        light.attenuationEndDistance = end
        light.attenuationFalloffExponent = exponent
        node.light = light
        node.name = name
    }

    private func paintGlass(_ glass: SCNNode?, emission: Double) {
        glass?.geometry?.firstMaterial?.emission.contents = NSColor(
            srgbRed: 0.95, green: 0.62, blue: 0.25, alpha: CGFloat(emission))
    }

    private func applyRadioGlow(animated: Bool, sample: GardenLighting.Sample? = nil) {
        let resolved = sample ?? GardenLighting.sample(
            hourValue: resolvedHour,
            mode: mode,
            evenLight: evenLight)
        let on = musicPlaying && (evenLight
            || resolved.radioGlowAllowed
            || resolved.period == .sunset
            || resolved.period == .night
            || mode == .night
            || mode == .sunset)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.35 : 0
        radioGlowNode.light?.intensity = on ? 280 : 0
        SCNTransaction.commit()
    }

    private func color(_ rgb: GardenLighting.RGB) -> NSColor {
        NSColor(calibratedRed: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1)
    }
}
