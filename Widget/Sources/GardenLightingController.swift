import AppKit
import RealityKit

/// Drives the garden sun, fill, sky, lanterns and radio dial from the Mac clock
/// or from a hamburger-menu override. RealityKit uses one directional sun plus
/// point-light lantern pools; ambient fill comes from IBL intensity.
@MainActor
final class GardenLightingController {
    static let modeKey = "veraCity.lighting.mode"
    static let evenLightKey = "veraCity.lighting.evenLight"

    private(set) var mode: GardenLighting.Mode = .auto
    private(set) var evenLight = false
    private(set) var timeOfDay = GardenTimeOfDay()
    private(set) var indoor = false
    private let sun = DirectionalLight()
    private let ambientFill = PointLight()
    private let lantern = PointLight()
    private let radioGlow = PointLight()
    private let indoorRim = PointLight()
    private let indoorFill = PointLight()
    private let skyDome = ModelEntity()
    private weak var lanternGlass: Entity?
    private var lampNodes: [PointLight] = []
    private var lampGlasses: [Entity] = []
    private weak var view: ARView?
    private weak var world: Entity?
    private weak var camera: PerspectiveCamera?
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var musicPlaying = false
    private var attached = false
    var onSample: ((GardenLighting.Sample, Bool) -> Void)?

    func attach(to view: ARView, world: Entity, radioPosition: GardenVec3, camera: PerspectiveCamera? = nil) {
        self.view = view
        self.world = world
        self.camera = camera
        if attached {
            apply(animated: false)
            return
        }
        attached = true

        sun.name = "GardenSun"
        sun.light = DirectionalLightComponent(color: .white, intensity: 8_000)
        world.addChild(sun)

        ambientFill.name = "GardenAmbient"
        ambientFill.light = PointLightComponent(
            color: .white, intensity: 0, attenuationRadius: 28, attenuationFalloffExponent: 1.2)
        ambientFill.position = SIMD3(0, 7.5, 0)
        world.addChild(ambientFill)

        skyDome.name = "GardenSky"
        skyDome.model = ModelComponent(
            mesh: .generateSphere(radius: 36),
            materials: [GardenReality.unlit(GardenReality.color(0.62, 0.80, 0.95))])
        world.addChild(skyDome)

        configureWarmOmni(lantern, name: "TrellisLanternLight",
                          radius: Float(GardenLighting.lanternAttenuationEnd))
        lantern.position = SIMD3(0.0, -0.30, 0.0)

        radioGlow.light = PointLightComponent(
            color: GardenReality.color(1.0, 0.72, 0.32),
            intensity: 0,
            attenuationRadius: 1.6,
            attenuationFalloffExponent: 2)
        radioGlow.position = SIMD3(Float(radioPosition.x), Float(radioPosition.y) + 0.04, Float(radioPosition.z) + 0.06)
        radioGlow.name = "RadioDialGlow"
        world.addChild(radioGlow)

        indoorRim.light = PointLightComponent(
            color: GardenReality.color(0.42, 0.82, 0.95),
            intensity: 0,
            attenuationRadius: 14,
            attenuationFalloffExponent: 1.4)
        indoorRim.position = SIMD3(-4.2, 3.4, -3.6)
        indoorRim.name = "ApartmentRim"
        world.addChild(indoorRim)

        indoorFill.light = PointLightComponent(
            color: GardenReality.color(1.0, 0.82, 0.62),
            intensity: 0,
            attenuationRadius: 7.5,
            attenuationFalloffExponent: 2)
        indoorFill.position = SIMD3(-0.4, 2.4, 0.2)
        indoorFill.name = "ApartmentFill"
        world.addChild(indoorFill)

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
    func attachTrellisLantern(to lanternHost: Entity, bulbOffset: SIMD3<Float>, glass: Entity?) {
        lantern.removeFromParent()
        lantern.position = bulbOffset
        lanternHost.addChild(lantern)
        lanternGlass = glass
        apply(animated: false)
    }

    func resetOutdoorLights() {
        for lamp in lampNodes { lamp.removeFromParent() }
        lampNodes.removeAll()
        lampGlasses.removeAll()
        lanternGlass = nil
        lantern.light.intensity = 0
        lantern.removeFromParent()
    }

    func attachLamppost(to post: Entity, bulbOffset: SIMD3<Float>, glass: Entity?) {
        let light = PointLight()
        configureWarmOmni(light, name: "GardenLampLight",
                          radius: Float(GardenLighting.lampAttenuationEnd))
        light.position = bulbOffset
        post.addChild(light)
        lampNodes.append(light)
        if let glass { lampGlasses.append(glass) }
        apply(animated: false)
    }

    var lanternWorldPosition: SIMD3<Float> {
        lantern.position(relativeTo: nil)
    }

    var lampWorldPositions: [SIMD3<Float>] {
        lampNodes.map { $0.position(relativeTo: nil) }
    }

    func setMusicPlaying(_ playing: Bool) {
        musicPlaying = playing
        applyRadioGlow(animated: true)
    }

    func startClock() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            GardenActor.onMain {
                guard let self, self.timeOfDay.liveClock, self.mode == .auto else { return }
                self.apply(animated: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                GardenActor.onMain { self?.apply(animated: true) }
            }
        }
    }

    func stopClock() {
        timer?.invalidate()
        timer = nil
    }

    func apply(animated: Bool) {
        _ = animated
        let hourValue = resolvedHour
        var sample = GardenLighting.sample(hourValue: hourValue, mode: mode, evenLight: evenLight)
        if indoor {
            sample = GardenLighting.indoorSample(from: sample, evenLight: evenLight)
        }
        sun.light.color = color(sample.sunColor)
        sun.light.intensity = sunLux(sample)
        let castsShadow = sample.period != .night && !evenLight
        sun.shadow = castsShadow ? stageShadow() : nil
        aimSun(elevation: sample.sunElevation, azimuth: sample.sunAzimuth)

        ambientFill.light.color = color(sample.ambientColor)
        ambientFill.light.intensity = ambientLumens(sample)

        let sky = color(sample.sky)
        view?.environment.background = .color(sky)
        var skyMaterial = GardenReality.unlit(sky)
        skyMaterial.faceCulling = .none
        if var model = skyDome.model {
            model.materials = [skyMaterial]
            skyDome.model = model
        }
        let env = max(0.03, sample.environmentIntensity)
        view?.environment.lighting.intensityExponent = Float(log2(env) + sample.exposureOffset)
        _ = GardenTimeOfDay.fogStart(hour: hourValue, evenLight: evenLight)
        _ = GardenTimeOfDay.fogEnd(hour: hourValue, evenLight: evenLight)
        _ = GardenTimeOfDay.fogDensity(hour: hourValue, evenLight: evenLight)

        let lanternGlow = (evenLight || indoor) ? 0 : sample.lanternIntensity
        let lampGlow = (evenLight || indoor) ? 0 : sample.lampIntensity
        indoorRim.light.intensity = indoor ? Float(evenLight ? 2_400 : 1_800) : 0
        indoorFill.light.intensity = indoor ? Float(evenLight ? 2_200 : (sample.period == .night ? 1_500 : 1_800)) : 0
        lantern.light.intensity = lanternLumens(lanternGlow)
        for lamp in lampNodes {
            lamp.light.intensity = lanternLumens(lampGlow)
        }
        let emission = (evenLight || indoor) ? 0 : sample.lanternEmission
        paintGlass(lanternGlass, emission: emission)
        for glass in lampGlasses {
            paintGlass(glass, emission: emission)
        }
        applyCameraTone(sample)
        applyRadioGlow(animated: animated, sample: sample)
        onSample?(sample, evenLight)
    }

    private func applyCameraTone(_ sample: GardenLighting.Sample) {
        guard let camera else { return }
        camera.camera.near = 0.05
        camera.camera.far = 80
        _ = GardenLighting.wantsHDR
        _ = GardenLighting.wantsExposureAdaptation
        _ = sample.bloomIntensity
        _ = sample.bloomThreshold
    }

    private func configureWarmOmni(_ light: PointLight, name: String, radius: Float) {
        light.light = PointLightComponent(
            color: GardenReality.color(1.0, 0.65, 0.30),
            intensity: 0,
            attenuationRadius: radius,
            attenuationFalloffExponent: Float(GardenLighting.attenuationFalloffExponent))
        light.name = name
    }

    private func paintGlass(_ glass: Entity?, emission: Double) {
        guard let glass else { return }
        GardenAssetLoader.rewriteMaterials(glass) { material in
            var pbr = GardenAssetLoader.asPBR(material)
            pbr.emissiveColor = .init(color: GardenReality.color(0.95, 0.62, 0.25))
            pbr.emissiveIntensity = Float(emission)
            return pbr
        }
    }

    private func applyRadioGlow(animated: Bool, sample: GardenLighting.Sample? = nil) {
        _ = animated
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
        radioGlow.light.intensity = on ? 1_600 : 0
    }

    private func aimSun(elevation: Double, azimuth: Double) {
        let elev = Float(elevation) * .pi / 180
        let azim = Float(azimuth) * .pi / 180
        let from = SIMD3<Float>(
            sin(azim) * cos(elev) * 8,
            max(0.4, sin(elev) * 8),
            cos(azim) * cos(elev) * 8)
        // Keep the shadow frustum locked to the stage center so orbiting the
        // camera cannot walk the cascade off the lawn or apartment floor.
        sun.look(at: .zero, from: from, relativeTo: nil)
        sun.position = from
    }

    private func stageShadow() -> DirectionalLightComponent.Shadow {
        var shadow = DirectionalLightComponent.Shadow()
        shadow.shadowProjection = .automatic(maximumDistance: 28)
        shadow.depthBias = 2.5
        return shadow
    }

    private func sunLux(_ sample: GardenLighting.Sample) -> Float {
        let scale: Float = sample.period == .night && !evenLight ? 2.4 : 8.0
        return max(20, Float(sample.sunIntensity) * scale)
    }

    private func ambientLumens(_ sample: GardenLighting.Sample) -> Float {
        max(40, Float(sample.ambientIntensity) * 6.5)
    }

    private func lanternLumens(_ sceneKitIntensity: Double) -> Float {
        Float(sceneKitIntensity) * 7.2
    }

    private func color(_ rgb: GardenLighting.RGB) -> NSColor {
        GardenReality.color(rgb)
    }
}
