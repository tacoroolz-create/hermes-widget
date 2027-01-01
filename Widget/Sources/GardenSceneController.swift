import AppKit
import AVFoundation
import Combine
import RealityKit
import simd

/// Assembles the tea garden, plays Vera's clips, and walks her along the
/// waypoint graph. All RealityKit mutation stays on the main actor.
@MainActor
final class GardenSceneController {
    let world = AnchorEntity(world: .zero)
    let cameraEntity = PerspectiveCamera()
    let lighting = GardenLightingController()
    let fireflies = GardenFireflyController()
    let daytimeLife = GardenDayLifeController()
    let rain = GardenRainController()
    let cat = GardenCatController()
    let apartmentFiller = GardenApartmentFillerController()
    let ambienceEngine = GardenAmbienceEngine()
    let face = GardenFaceController()
    let cloth = GardenClothController()
    let gestures = OpenANIGestureController()
    let pipEye = PipEyeCoreController()
    let celShading = GardenCelShading()
    var shadingMode: GardenCelShading.Mode { celShading.mode }
    private var gestureUpdateSub: Cancellable?
    private(set) var layout: GardenLayout
    private(set) var cameraPose: GardenCamera.Pose
    private var cameraHome: GardenCamera.Pose
    private(set) var lock = GardenLock()
    private(set) var ambience = GardenAmbience()
    private(set) var swayEnabled = GardenSway.defaultOn
    private(set) var dress = GardenWardrobe.Preset.classicCream
    private(set) var catVisible = GardenCat.defaultVisible
    private(set) var character = GardenRoster.Character.vera
    private(set) var outfit = GardenRoster.Outfit.veraWhiteDress
    private(set) var stage = GardenRoster.Stage.teaGarden
    private var originalDressMaterials: [ObjectIdentifier: [any Material]] = [:]
    private var teaSipWork: DispatchWorkItem?
    private var teaSipPick = 0
    private var sippingTea = false
    private var lastIntent = GardenIntent()
    var onToast: ((String) -> Void)?
    var veraWorldPosition: GardenVec3 {
        GardenVec3(x: Double(veraRoot.position.x), y: 0, z: Double(veraRoot.position.z))
    }
    private var machine = GardenStateMachine()
    private let characterSlots = GardenClothReady.makeHierarchy(named: "Vera")
    private var veraRoot: Entity { characterSlots.root }
    private var characterBody: Entity { characterSlots.body }
    private var clipAnimations: [String: AnimationResource] = [:]
    private var clipSources: [Entity] = []
    private var playback: AnimationPlaybackController?
    private var animationRoot: Entity?
    private var currentClip = "idle"
    private var propNodes: [String: Entity] = [:]
    private var teacupNode: Entity?
    private var bookNode: Entity?
    private var rightHand: Entity?
    private var leftHand: Entity?
    private var headJoint: Entity?
    private var neckJoint: Entity?
    private var hipsJoint: Entity?
    private var skeletalModel: Entity?
    private var rightHandJointIndex: Int?
    private var holdingTeacup = false
    private var holdingBook = false
    private var propFollowTimer: Timer?
    private var speaking = false
    private var attentionUntil = Date.distantPast
    private var lookAmount: Float = 0
    private var attentionTimer: Timer?
    private var walkTimer: Timer?
    private var standLockTimer: Timer?
    private var routineWork: DispatchWorkItem?
    private var turnWork: DispatchWorkItem?
    private var clipFinishWork: DispatchWorkItem?
    private var routine = GardenRoutineClock()
    private var restoreClip = "idle"
    private var sunriseActive = false
    private var userOverride = false
    private var pendingWalkWaypoint: String?
    private var walkPath: [GardenVec3] = []
    private var walkIndex = 0
    private var walkGoal: String?
    private var occupyAnchor: String?
    private var yaw: Double = 0
    private var roamPick = 0
    private var spriteIdleWork: DispatchWorkItem?
    private var spriteIdlePick = 0
    private var lastSpriteIdle: String?
    private var plantedPosition = SIMD3<Float>.zero
    private var importedRoot: Entity?
    private var importedRootRest = SIMD3<Float>.zero
    private var cameraLerp: Timer?
    private var attachedToView = false
    var onSnapshot: ((GardenSnapshot) -> Void)?

    var snapshot: GardenSnapshot { machine.snapshot }

    init() {
        let selection = GardenRoster.restore()
        character = selection.character
        outfit = GardenRoster.restoreOutfit(for: selection.character)
        stage = selection.stage
        let loaded = GardenAssetLoader.loadLayout(stage: stage) ?? GardenLayout(
            version: 1,
            veraHeightMeters: 1.7,
            veraPosition: GardenVec3(x: -0.95, y: 0, z: 1.55),
            veraRotationY: 0,
            camera: GardenLayout.Camera(
                position: GardenVec3(x: 4.6, y: 5.4, z: 9.2),
                lookAt: GardenVec3(x: -0.2, y: 0.55, z: -0.1),
                fovDegrees: 50.7),
            props: [],
            anchors: [:],
            waypoints: [:],
            edges: [],
            lampposts: GardenLayout.fallbackLampposts)
        layout = loaded
        cameraHome = GardenCamera.pose(from: loaded.camera)
        cameraPose = cameraHome
        restoreCompanionPreferences()
        assemble()
    }

    func attach(to view: ARView) {
        if world.parent == nil {
            view.scene.addAnchor(world)
        }
        lighting.onSample = { [weak self] sample, evenLight in
            self?.applyAtmosphere(sample: sample, evenLight: evenLight, animated: true)
            self?.refreshAmbience()
        }
        lighting.attach(to: view, world: world, radioPosition: radioPosition(), camera: cameraEntity)
        if !attachedToView {
            lighting.setIndoor(!stage.isOutdoor)
            placeOutdoorLightsIfNeeded()
            attachedToView = true
        }
        gestureUpdateSub?.cancel()
        gestureUpdateSub = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.tickGestures(deltaTime: event.deltaTime)
        }
        play(clip: currentClip)
    }

    func apply(intent: GardenIntent) {
        lastIntent = intent
        let previous = machine.snapshot.activity
        let cues = machine.apply(intent)
        let activity = machine.snapshot.activity
        // refreshGarden reapplies the same intent every 0.5s. Cancelling the
        // turn on those repeats stopped the walk before it started: she faced
        // the radio, chair, or lounge and never left the spot.
        if activity != previous {
            if activity != .roam {
                userOverride = true
                cancelAutonomousWork()
                cancelTeaSip()
            } else if previous != .roam {
                userOverride = false
            }
        } else if activity != .roam {
            userOverride = true
        }
        run(cues)
        lighting.setMusicPlaying(intent.musicPlaying)
        face.setSpeaking(speaking)
        refreshAmbience()
        updateSway()
        onSnapshot?(machine.snapshot)
        if lock.pausesRoutine {
            if activity == .roam && previous != .roam {
                applyLockSpot(lock.spot ?? .here, shouldWalk: true)
            }
            return
        }
        if activity == .roam && previous != .roam {
            resumeRoutineAfterUserAction(previous: previous)
        } else if activity == .roam && !userOverride && !routine.pending && walkTimer == nil
                    && turnWork == nil && currentClip == "idle" && routineWork == nil {
            startRoutine(GardenRoutine.resumeStep(after: .roam, waypoint: machine.snapshot.waypoint))
        }
    }

    /// Play a one-shot emote. Automatic chat reactions only fire while she
    /// is standing idle; the hamburger buttons may interrupt a sit or walk.
    func playEmote(_ id: String, manual: Bool = false) {
        guard GardenEmotes.emoteIDs.contains(id) || GardenEmotes.spriteIdleIDs.contains(id)
                || id == GardenEmotes.fallbackIdle.id
                || id == "look_around" || id == "sunrise" || id == GardenSway.clipID else { return }
        if !manual {
            guard machine.snapshot.activity == .roam, walkTimer == nil, currentClip == "idle" else { return }
        }
        if walkTimer != nil {
            stopWalking(plant: true)
        }
        cancelAutonomousWork()
        restoreClip = GardenEmotes.loops(machine.snapshot.clip) ? machine.snapshot.clip : "idle"
        if restoreClip == "walk" || restoreClip == GardenSway.clipID { restoreClip = "idle" }
        if id == "sunrise" {
            playSunriseSalutation()
            return
        }
        if id == GardenSway.clipID {
            playOneShot(clipAnimations[GardenSway.clipID] == nil ? "idle" : GardenSway.clipID)
            return
        }
        if GardenEmotes.spriteIdleIDs.contains(id), clipAnimations[id] == nil {
            return
        }
        playOneShot(id)
    }

    func playExpression(_ expression: String) {
        face.setMood(expression)
        guard let emote = GardenEmotes.emote(forExpression: expression) else { return }
        playEmote(emote, manual: false)
    }

    func requestRoam() {
        lock.unlock()
        apply(intent: GardenIntent(roamRequested: true))
        userOverride = false
        resumeRoutineAfterUserAction(previous: machine.snapshot.activity)
    }

    // MARK: - Assembly

    private func assemble() {
        assembleStageProps()
        loadCharacter()
        cameraEntity.camera = PerspectiveCameraComponent(
            near: 0.05, far: 80, fieldOfViewInDegrees: Float(layout.camera.fovDegrees))
        cameraEntity.name = "GardenCamera"
        world.addChild(cameraEntity)
        world.addChild(fireflies.root)
        world.addChild(daytimeLife.root)
        world.addChild(rain.root)
        world.addChild(apartmentFiller.root)
        apartmentFiller.setVisible(GardenApartmentFiller.isVisible(stage: stage))
        if cat.assetPresent {
            world.addChild(cat.root)
        }
        cat.setVisible(catVisible)
        let now = Date()
        let hour = Calendar.current.component(.hour, from: now)
        let minute = Calendar.current.component(.minute, from: now)
        let sample = GardenLighting.sample(
            hour: hour, minute: minute, mode: lighting.mode, evenLight: lighting.evenLight)
        applyAtmosphere(sample: sample, evenLight: lighting.evenLight, animated: false)
        applyCamera(animated: false)

        veraRoot.position = SIMD3(Float(layout.veraPosition.x), 0, Float(layout.veraPosition.z))
        plantedPosition = veraRoot.position
        yaw = layout.veraRotationY
        veraRoot.orientation = GardenReality.yaw(yaw)
        play(clip: "idle")
        if character.dressPickerEnabled && outfit.supportsDressColorPresets { applyDress(dress) }
        celShading.apply(to: [world])
        rain.apply(rain: stage.showsRainStreaks ? ambience.rain : 0, animated: false)
        refreshAmbience()
        startRoutine(.standCenter)
    }

    private func radioPosition() -> GardenVec3 {
        layout.prop(id: "prop_vintage_radio")?.position
            ?? GardenVec3(x: -1.77, y: 0.72, z: -0.47)
    }

    private func assembleStageProps() {
        for prop in layout.props {
            let reading = prop.id == "prop_hinged_book" || prop.id == "prop_tablet"
            let asset = reading ? character.readingPropFile : prop.asset
            let propID = reading ? character.readingPropID : prop.id
            let node = GardenAssetLoader.loadEntity(asset: asset) {
                GardenAssetLoader.placeholderProp(id: propID)
            }
            node.name = propID
            node.position = GardenReality.vec(prop.position)
            node.orientation = GardenReality.yaw(prop.rotationY)
            node.scale = SIMD3(repeating: Float(prop.scale))
            world.addChild(node)
            propNodes[prop.id] = node
            propNodes[propID] = node
            if prop.id == "prop_teacup" { teacupNode = node }
            if reading { bookNode = node }
        }
        if layout.props.isEmpty {
            let stageNode = GardenAssetLoader.placeholderProp(id: "garden_stage")
            world.addChild(stageNode)
        }
    }

    private func loadCharacter() {
        veraRoot.name = character.menuTitle
        clipAnimations.removeAll()
        clipSources.removeAll()
        originalDressMaterials.removeAll()
        playback?.stop()
        playback = nil
        celShading.clearCache(under: characterBody)
        for child in Array(characterBody.children) { child.removeFromParent() }
        let idleAsset = GardenRoster.idleAsset(character: character, outfit: outfit)
        let idle = GardenAssetLoader.loadEntity(asset: idleAsset) {
            GardenAssetLoader.placeholderVera()
        }
        GardenAssetLoader.sanitizeCharacterMaterials(idle)
        characterBody.addChild(idle)
        importedRoot = idle
        importedRootRest = idle.position
        animationRoot = GardenAssetLoader.animatedRoot(in: idle)
        if veraRoot.parent == nil {
            world.addChild(veraRoot)
        }

        if let idleAnimation = GardenAssetLoader.firstAnimation(in: idle) {
            clipAnimations["idle"] = idleAnimation
        }
        var others: [(String, String)] = [
            ("walk", "vera_walk.usdz"),
            ("sit_chair_tea", "vera_sit_chair_tea.usdz"),
            ("turn_radio", "vera_turn_radio.usdz"),
            ("sit_lounge_read", "vera_sit_lounge_read.usdz"),
            ("stretch", "vera_stretch.usdz"),
        ]
        for clip in GardenEmotes.idleMovements + GardenEmotes.emotes
            + [GardenEmotes.sunriseSalutation, GardenEmotes.teaSip]
            + GardenEmotes.spriteIdleMovements {
            others.append((clip.id, clip.file))
        }
        for (clip, file) in others {
            let files = GardenEmotes.clipFiles(for: clip)
            for candidate in (files.isEmpty ? [file] : files) {
                let resolved = GardenRoster.clipFile(character: character, veraFile: candidate)
                guard let loaded = GardenAssetLoader.loadAnimation(asset: resolved) else { continue }
                clipSources.append(loaded.entity)
                clipAnimations[clip] = loaded.animation
                break
            }
        }
        scheduleSpriteIdle()
        rightHand = GardenAssetLoader.findRightHand(veraRoot)
        leftHand = GardenAssetLoader.findLeftHand(veraRoot)
        headJoint = GardenAssetLoader.findHead(veraRoot)
        neckJoint = GardenAssetLoader.findNeck(veraRoot)
        hipsJoint = GardenAssetLoader.findHips(veraRoot)
        if let hand = GardenAssetLoader.skeletalHand(in: veraRoot) {
            skeletalModel = hand.0
            rightHandJointIndex = hand.1
        } else {
            skeletalModel = GardenAssetLoader.skeletalEntity(in: veraRoot)
            rightHandJointIndex = skeletalModel.flatMap { GardenAssetLoader.rightHandJointIndex(in: $0) }
        }
        startAttention()
        startPropFollow()
        GardenReality.enableCollision(veraRoot)
        GardenReality.addCollisionBox(veraRoot, size: SIMD3(0.55, 1.7, 0.45))
        veraRoot.position.y = 0
        gestures.attach(modelEntity: skeletalModel as? ModelEntity, characterRoot: veraRoot)
        face.attach(to: veraRoot)
        pipEye.attach(to: veraRoot)
        face.setClip(currentClip)
        cloth.attach(
            characterRoot: veraRoot,
            hips: hipsJoint,
            outdoor: stage.isOutdoor,
            breeze: ambience.breeze)
        cloth.setBreeze(ambience.breeze, outdoor: stage.isOutdoor)
        celShading.apply(to: [world])
    }

    // MARK: - Cues

    private func run(_ cues: [GardenCue]) {
        for cue in cues {
            switch cue {
            case .walk(let waypoint):
                walk(to: waypoint)
            case .occupy(let anchor):
                occupy(anchor)
            case .play(let clip):
                play(clip: clip)
            case .attachTeacup:
                attachTeacup()
            case .releaseTeacup:
                releaseTeacup()
            case .pickBook:
                pickBook()
            case .openBook:
                setBook(open: true)
            case .closeBook:
                setBook(open: false)
            case .releaseBook:
                releaseBook()
            case .radioGlow(let on):
                lighting.setMusicPlaying(on)
            }
        }
    }

    private func walk(to waypoint: String) {
        occupyAnchor = nil
        stopStandLock()
        cancelTurn()
        let startID = GardenPath.nearestWaypoint(
            to: GardenVec3(x: Double(veraRoot.position.x),
                           y: 0,
                           z: Double(veraRoot.position.z)),
            layout: layout) ?? machine.snapshot.waypoint
        let graph = GardenPath.adjacency(waypoints: Array(layout.waypoints.keys), edges: layout.edges)
        let ids = GardenPath.shortest(from: startID, to: waypoint, graph: graph)
        var points: [GardenVec3] = ids.compactMap { layout.waypoints[$0]?.position }
        if points.isEmpty, let goal = layout.waypoints[waypoint]?.position {
            points = [goal]
        }
        let here = GardenVec3(x: Double(veraRoot.position.x), y: 0, z: Double(veraRoot.position.z))
        if let first = points.first, here.distance(to: first) < 0.22, points.count > 1 {
            points.removeFirst()
        }
        walkPath = points
        walkIndex = 0
        walkGoal = waypoint
        pendingWalkWaypoint = waypoint
        guard let first = points.first else {
            finishWalk()
            return
        }
        startStandLock()
        turn(toward: first) { [weak self] in
            guard let self else { return }
            guard self.pendingWalkWaypoint == waypoint else { return }
            self.stopStandLock()
            self.play(clip: "walk")
            self.startWalkTimer()
        }
    }

    private func startWalkTimer() {
        walkTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            GardenActor.onMain { self?.stepWalk() }
        }
        RunLoop.main.add(timer, forMode: .common)
        walkTimer = timer
    }

    private func stepWalk() {
        guard GardenLocomotion.translatesRoot(clip: currentClip) else {
            stopWalking(plant: true)
            return
        }
        guard walkIndex < walkPath.count else {
            finishWalk()
            return
        }
        let target = walkPath[walkIndex]
        let here = GardenVec3(x: Double(veraRoot.position.x), y: 0, z: Double(veraRoot.position.z))
        let dist = here.distance(to: target)
        let speed = GardenLocomotion.walkSpeedMetersPerSecond
        let step = speed / 30.0
        if dist <= step {
            veraRoot.position = SIMD3(Float(target.x), 0, Float(target.z))
            plantedPosition = veraRoot.position
            walkIndex += 1
            if walkIndex >= walkPath.count { finishWalk() }
            return
        }
        let t = step / dist
        let next = here.lerp(to: target, t: t)
        let desiredYaw = here.yaw(toward: target)
        yaw = GardenMath.lerpAngle(from: yaw, to: desiredYaw, t: 0.25)
        veraRoot.position = SIMD3(Float(next.x), 0, Float(next.z))
        plantedPosition = veraRoot.position
        veraRoot.orientation = GardenReality.yaw(yaw)
        followCameraIfNeeded()
    }

    private func finishWalk() {
        let goal = walkGoal ?? machine.snapshot.waypoint
        walkGoal = nil
        stopWalking(plant: true)
        let cues = machine.noteArrived(at: goal)
        run(cues)
        onSnapshot?(machine.snapshot)
        if machine.snapshot.activity == .radio || machine.snapshot.activity == .stretch {
            scheduleClipFinish(machine.snapshot.clip, after: machine.snapshot.activity == .stretch ? 2.4 : 2.0)
        }
        if lock.pausesRoutine {
            settleLockedSpot()
            return
        }
        if machine.snapshot.activity == .roam && !userOverride {
            advanceRoutineAfterArrival()
        }
    }

    private func occupy(_ anchorID: String) {
        occupyAnchor = anchorID
        guard let anchor = layout.anchors[anchorID] else { return }
        stopWalking(plant: false)
        veraRoot.position = SIMD3(Float(anchor.position.x), 0, Float(anchor.position.z))
        plantedPosition = veraRoot.position
        turn(toYaw: anchor.rotationY, then: nil)
        lockStanding()
    }

    private func play(clip: String) {
        gestures.noteClipChanged()
        currentClip = clip
        if GardenLocomotion.shouldCancelWalk(playing: clip) {
            stopWalking(plant: true)
        }
        if let animation = clipAnimations[clip], let root = animationRoot ?? importedRoot {
            let resource = GardenEmotes.loops(clip) ? animation.repeat() : animation
            playback = root.playAnimation(
                resource,
                transitionDuration: GardenRoutine.crossfadeDuration,
                startsPaused: false)
            playback?.speed = Float(GardenEmotes.speed(of: clip, sunrise: sunriseActive))
        }
        face.setClip(clip)
        if clip == "idle" {
            if spriteIdleWork == nil { scheduleSpriteIdle() }
        } else {
            cancelSpriteIdle()
        }
        if GardenLocomotion.shouldCancelWalk(playing: clip) {
            lockStanding()
            startStandLock()
        }
        if GardenTeaSip.isSeatedTea(clip: clip) {
            scheduleTeaSipIfNeeded()
        } else {
            cancelTeaSip()
        }
        followCameraIfNeeded()
    }

    private func playOneShot(_ clip: String) {
        play(clip: clip)
        scheduleOneShotReturn(clip, after: GardenEmotes.wallDuration(of: clip, sunrise: sunriseActive))
    }

    private func playSunriseSalutation() {
        sunriseActive = true
        let sequence = GardenEmotes.sequence(for: "sunrise", available: Array(clipAnimations.keys))
        if sequence == [GardenEmotes.sunriseSalutation.id] {
            playOneShot(GardenEmotes.sunriseSalutation.id)
            return
        }
        play(clip: "yoga")
        clipFinishWork?.cancel()
        let yogaWait = GardenEmotes.wallDuration(of: "yoga", sunrise: true)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.currentClip == "yoga" else { return }
            self.play(clip: "stretch_yawn")
            self.scheduleOneShotReturn("stretch_yawn",
                                       after: GardenEmotes.wallDuration(of: "stretch_yawn", sunrise: true))
        }
        clipFinishWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + yogaWait, execute: work)
    }

    private func scheduleOneShotReturn(_ clip: String, after delay: TimeInterval) {
        clipFinishWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.currentClip == clip else { return }
            let next = self.restoreClip
            self.restoreClip = "idle"
            self.sunriseActive = false
            self.play(clip: next)
            if self.machine.snapshot.activity == .roam && !self.userOverride {
                self.finishIdleMoveIfNeeded()
            } else if self.machine.snapshot.activity == .roam {
                self.resumeRoutineAfterUserAction(previous: .roam)
            }
        }
        clipFinishWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Cancel any in-flight translation and pin her to the lawn.
    private func stopWalking(plant: Bool) {
        walkTimer?.invalidate()
        walkTimer = nil
        walkPath = []
        walkIndex = 0
        pendingWalkWaypoint = nil
        if plant { lockStanding() }
    }

    private func lockStanding() {
        guard !gestures.isOverridingPose else { return }
        var planted = plantedPosition
        planted.y = 0
        veraRoot.position = planted
        importedRoot?.position = importedRootRest
        veraRoot.orientation = GardenReality.yaw(yaw)
    }

    private func startStandLock() {
        standLockTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            GardenActor.onMain {
                guard let self else { return }
                guard GardenLocomotion.shouldCancelWalk(playing: self.currentClip) else { return }
                self.lockStanding()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        standLockTimer = timer
    }

    private func stopStandLock() {
        standLockTimer?.invalidate()
        standLockTimer = nil
        plantedPosition = SIMD3(veraRoot.position.x, 0, veraRoot.position.z)
    }

    private func scheduleClipFinish(_ clip: String, after delay: TimeInterval) {
        clipFinishWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let cues = self.machine.noteClipFinished(clip)
            self.run(cues)
            self.onSnapshot?(self.machine.snapshot)
            if self.machine.snapshot.activity == .roam {
                self.userOverride = false
                self.resumeRoutineAfterUserAction(previous: clip == "stretch" ? .stretch : .radio)
            }
        }
        clipFinishWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Props

    /// RightHand local frame from the Milestone 0 spike: palm faces -X,
    /// fingers +Y, thumb +Z. The cup sits in the palm by the handle.
    private let palmOffset = SIMD3<Float>(-0.0723, 0.110, -0.0270)
    private let palmOrientation = GardenReality.euler(x: .pi / 2, y: 0, z: 0)

    private func attachTeacup() {
        guard let cup = teacupNode else { return }
        holdingTeacup = true
        if let rest = layout.anchors["teacup_rest"] {
            cup.scale = SIMD3(repeating: Float(rest.scale))
        }
        if !followHeldProp(cup, offset: palmOffset, orientation: palmOrientation) {
            guard let hand = rightHand else { return }
            cup.removeFromParent()
            cup.position = palmOffset
            cup.orientation = palmOrientation
            hand.addChild(cup)
        }
    }

    private func releaseTeacup() {
        holdingTeacup = false
        guard let cup = teacupNode, let rest = layout.anchors["teacup_rest"] else { return }
        cup.removeFromParent()
        cup.position = GardenReality.vec(rest.position)
        cup.orientation = GardenReality.yaw(rest.rotationY)
        cup.scale = SIMD3(repeating: Float(rest.scale))
        world.addChild(cup)
    }

    private func pickBook() {
        guard let book = bookNode else { return }
        holdingBook = true
        setBook(open: true)
        let offset = SIMD3<Float>(-0.04, 0.08, 0.02)
        let orientation = GardenReality.euler(x: -0.4, y: 0, z: 0)
        if followHeldProp(book, offset: offset, orientation: orientation) { return }
        guard let lounge = layout.anchors["lounge_seat"] else { return }
        book.removeFromParent()
        book.position = SIMD3(
            Float(lounge.position.x),
            Float(lounge.position.y) + 0.18,
            Float(lounge.position.z) + 0.28)
        book.orientation = orientation
        world.addChild(book)
    }

    private func releaseBook() {
        holdingBook = false
        guard let book = bookNode,
              let rest = layout.anchors["book_rest"] ?? layout.anchors["tablet_rest"] else { return }
        setBook(open: false)
        book.removeFromParent()
        book.position = GardenReality.vec(rest.position)
        book.orientation = GardenReality.yaw(rest.rotationY)
        book.scale = SIMD3(repeating: Float(rest.scale))
        world.addChild(book)
    }

    private func startPropFollow() {
        propFollowTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            GardenActor.onMain { self?.tickHeldProps() }
        }
        RunLoop.main.add(timer, forMode: .common)
        propFollowTimer = timer
    }

    private func tickHeldProps() {
        if holdingTeacup, let cup = teacupNode {
            _ = followHeldProp(cup, offset: palmOffset, orientation: palmOrientation)
        }
        if holdingBook, let book = bookNode {
            _ = followHeldProp(
                book,
                offset: SIMD3<Float>(-0.04, 0.08, 0.02),
                orientation: GardenReality.euler(x: -0.4, y: 0, z: 0))
        }
    }

    /// USDZ joints are skeleton samples, not child entities. Read the live
    /// right-hand joint and place the prop in scene space so it rides the palm.
    @discardableResult
    private func followHeldProp(_ prop: Entity, offset: SIMD3<Float>, orientation: simd_quatf) -> Bool {
        guard let model = skeletalModel,
              let index = rightHandJointIndex,
              let joint = GardenAssetLoader.worldJointTransform(model: model, index: index)
        else { return false }
        prop.removeFromParent()
        world.addChild(prop)
        let palm = joint.translation + joint.rotation.act(offset)
        prop.setPosition(palm, relativeTo: nil)
        prop.setOrientation(joint.rotation * orientation, relativeTo: nil)
        return true
    }

    private func setBook(open: Bool) {
        guard character.usesBookHinge, let book = bookNode else { return }
        let left = GardenAssetLoader.findNamed(book, "BookHalf_Left")
        let right = GardenAssetLoader.findNamed(book, "BookHalf_Right")
        let angle: Float = open ? 1.15 : 0
        left?.orientation = GardenReality.euler(x: 0, y: 0, z: angle)
        right?.orientation = GardenReality.euler(x: 0, y: 0, z: -angle)
    }

    // MARK: - Calm routine

    private func cancelAutonomousWork() {
        routine.cancel()
        routineWork?.cancel()
        routineWork = nil
        cancelTurn()
        cancelSpriteIdle()
    }

    private func cancelSpriteIdle() {
        spriteIdleWork?.cancel()
        spriteIdleWork = nil
    }

    /// Standing idle only: not walking, sitting, dancing, or locked to a seat.
    private var canPlaySpriteIdle: Bool {
        guard walkTimer == nil, currentClip == "idle" else { return false }
        if lock.locked, lock.spot?.seatedClip != nil { return false }
        let clip = machine.snapshot.clip
        if clip == "sit_chair_tea" || clip == "sit_lounge_read" || clip == "walk"
            || clip == GardenSway.clipID {
            return false
        }
        return GardenEmotes.spriteIdleIDs.contains { clipAnimations[$0] != nil }
    }

    private func scheduleSpriteIdle() {
        cancelSpriteIdle()
        guard canPlaySpriteIdle else { return }
        spriteIdlePick += 1
        let delay = GardenEmotes.spriteIdleDelay(pick: spriteIdlePick + Int.random(in: 0...3))
        let work = DispatchWorkItem { [weak self] in
            self?.playScheduledSpriteIdle()
        }
        spriteIdleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func playScheduledSpriteIdle() {
        spriteIdleWork = nil
        guard canPlaySpriteIdle else { return }
        playAvailableIdleFidget()
    }

    private func playAvailableIdleFidget() {
        spriteIdlePick += 1
        guard let clip = GardenEmotes.spriteIdleFidget(
            pick: spriteIdlePick,
            available: Array(clipAnimations.keys),
            avoiding: lastSpriteIdle)
        else {
            if clipAnimations["look_around"] != nil {
                playOneShot("look_around")
            }
            return
        }
        lastSpriteIdle = clip
        restoreClip = "idle"
        playOneShot(clip)
    }

    private func cancelTurn() {
        turnWork?.cancel()
        turnWork = nil
    }

    private func startRoutine(_ step: GardenRoutine.Step) {
        guard machine.snapshot.activity == .roam, !userOverride, !lock.pausesRoutine else { return }
        cancelAutonomousWork()
        let token = routine.start(step)
        performRoutineStep(step, token: token)
    }

    private func performRoutineStep(_ step: GardenRoutine.Step, token: Int) {
        guard token == routine.generation, machine.snapshot.activity == .roam else { return }
        switch step {
        case .standCenter, .standAfterIdle, .standAfterTea:
            if step == .standAfterTea,
               machine.snapshot.clip == "sit_chair_tea" || machine.snapshot.teacupAttached {
                run(machine.standFromSeat())
                if let point = layout.waypoints["wp_chair"]?.position {
                    veraRoot.position = SIMD3(Float(point.x), 0, Float(point.z))
                    plantedPosition = veraRoot.position
                }
            }
            play(clip: "idle")
            if step == .standAfterTea {
                scheduleLookAroundHalfway(token: token, dwell: GardenRoutine.duration(for: step, cycle: routine.cycle))
            }
            scheduleRoutineAdvance(after: GardenRoutine.duration(for: step, cycle: routine.cycle), token: token)
        case .idleMove:
            restoreClip = "idle"
            let clip = GardenRoutine.idleClip(cycle: routine.cycle)
            if clip == "sunrise" {
                playSunriseSalutation()
            } else {
                playAvailableIdleFidget()
            }
        case .walkTea, .walkLounge, .walkCenter:
            if machine.snapshot.clip == "sit_chair_tea" || machine.snapshot.clip == "sit_lounge_read" {
                standUpThenWalk(to: GardenRoutine.waypoint(for: step) ?? "wp_center", token: token)
            } else if let waypoint = GardenRoutine.waypoint(for: step) {
                machine.noteRoam(to: machine.snapshot.waypoint)
                walk(to: waypoint)
            }
        case .sitTea:
            run(machine.beginRoutineTeaSit())
            scheduleTeaSipIfNeeded()
            scheduleRoutineAdvance(after: GardenRoutine.duration(for: step, cycle: routine.cycle), token: token)
        case .sitLounge:
            run(machine.beginRoutineLoungeSit())
            scheduleRoutineAdvance(after: GardenRoutine.duration(for: step, cycle: routine.cycle), token: token)
        }
    }

    private func scheduleRoutineAdvance(after delay: TimeInterval, token: Int) {
        routineWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.routine.finish(token: token) else { return }
            self.routineWork = nil
            self.startRoutine(self.routine.step)
        }
        routineWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleLookAroundHalfway(token: Int, dwell: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard token == self.routine.generation, self.currentClip == "idle" else { return }
            self.restoreClip = "idle"
            self.playAvailableIdleFidget()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell * 0.5, execute: work)
    }

    private func finishIdleMoveIfNeeded() {
        guard routine.step == .idleMove, routine.pending else { return }
        guard routine.finish(token: routine.generation) else { return }
        startRoutine(routine.step)
    }

    private func advanceRoutineAfterArrival() {
        guard GardenRoutine.isWalk(routine.step) else {
            play(clip: "idle")
            return
        }
        guard routine.finish(token: routine.generation) else { return }
        startRoutine(routine.step)
    }

    private func standUpThenWalk(to waypoint: String, token: Int) {
        run(machine.standFromSeat())
        let stand = machine.snapshot.waypoint == "wp_lounge" ? "wp_lounge" : "wp_chair"
        if let point = layout.waypoints[stand]?.position {
            veraRoot.position = SIMD3(Float(point.x), 0, Float(point.z))
            plantedPosition = veraRoot.position
        }
        play(clip: "idle")
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard token == self.routine.generation else { return }
            self.machine.noteRoam(to: self.machine.snapshot.waypoint)
            self.walk(to: waypoint)
        }
        routineWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + GardenRoutine.standUpPause, execute: work)
    }

    private func resumeRoutineAfterUserAction(previous: GardenActivity) {
        guard machine.snapshot.activity == .roam else { return }
        if lock.pausesRoutine {
            applyLockSpot(lock.spot ?? .here, shouldWalk: true)
            return
        }
        userOverride = false
        if machine.snapshot.clip == "sit_chair_tea" || previous == .chat {
            startRoutine(.sitTea)
            return
        }
        if machine.snapshot.clip == "sit_lounge_read" || previous == .focus || previous == .stretch {
            startRoutine(.sitLounge)
            return
        }
        startRoutine(GardenRoutine.resumeStep(after: previous, waypoint: machine.snapshot.waypoint))
    }

    private func turn(toward target: GardenVec3, then: (() -> Void)?) {
        let here = GardenVec3(x: Double(veraRoot.position.x), y: 0, z: Double(veraRoot.position.z))
        turn(toYaw: here.yaw(toward: target), then: then)
    }

    private func turn(toYaw desired: Double, then: (() -> Void)?) {
        cancelTurn()
        let from = yaw
        let delta = abs(GardenMath.shortestAngle(from: from, to: desired))
        yaw = desired
        if delta < 0.04 {
            veraRoot.orientation = GardenReality.yaw(desired)
            then?()
            return
        }
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
            GardenActor.onMain {
                guard let self else { timer.invalidate(); return }
                let t = min(1, Date().timeIntervalSince(start) / GardenRoutine.turnDuration)
                let eased = t * t * (3 - 2 * t)
                let current = GardenMath.lerpAngle(from: from, to: desired, t: eased)
                self.veraRoot.orientation = GardenReality.yaw(current)
                if t >= 1 {
                    timer.invalidate()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.turnWork = nil
            self.veraRoot.orientation = GardenReality.yaw(desired)
            then?()
        }
        turnWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + GardenRoutine.turnDuration, execute: work)
    }

    private func placeTrellisLantern() {
        let position = GardenLantern.position(in: layout)
        let bulb = GardenLantern.bulbOffset(in: layout)
        var lanternNode = propNodes[GardenLantern.propID]
        if lanternNode == nil,
           let root = GardenAssetLoader.resourceRoot(),
           GardenAssetPaths.resolveUSDZ("prop_trellis_lantern.usdz", root: root) != nil {
            let node = GardenAssetLoader.loadEntity(asset: "prop_trellis_lantern.usdz") {
                Entity()
            }
            node.name = GardenLantern.propID
            world.addChild(node)
            propNodes[GardenLantern.propID] = node
            lanternNode = node
        }
        let host = lanternNode ?? {
            let placeholder = Entity()
            placeholder.name = GardenLantern.propID
            world.addChild(placeholder)
            propNodes[GardenLantern.propID] = placeholder
            return placeholder
        }()
        host.position = GardenReality.vec(position)
        host.orientation = GardenReality.yaw(layout.anchors[GardenLantern.anchorID]?.rotationY ?? 0)
        let scale = layout.anchors[GardenLantern.anchorID]?.scale
            ?? layout.prop(id: GardenLantern.propID)?.scale
            ?? 1
        host.scale = SIMD3(repeating: Float(scale))
        GardenAssetLoader.stripEmbeddedLights(host)
        let glass = GardenAssetLoader.findNamed(host, "LanternGlass")
        lighting.attachTrellisLantern(to: host, bulbOffset: GardenReality.vec(bulb), glass: glass)
    }

    private func placeGardenLampposts() {
        let posts = layout.lampposts.isEmpty ? GardenLayout.fallbackLampposts : layout.lampposts
        for post in posts {
            let node: Entity
            if let root = GardenAssetLoader.resourceRoot(),
               GardenAssetPaths.resolveUSDZ("prop_garden_lamppost.usdz", root: root) != nil {
                node = GardenAssetLoader.loadEntity(asset: "prop_garden_lamppost.usdz") {
                    GardenAssetLoader.placeholderProp(id: post.id)
                }
            } else {
                node = GardenAssetLoader.placeholderProp(id: post.id)
            }
            node.name = post.id
            node.position = GardenReality.vec(post.position)
            node.orientation = GardenReality.yaw(post.rotationY)
            node.scale = SIMD3(repeating: Float(post.scale))
            GardenAssetLoader.stripEmbeddedLights(node)
            world.addChild(node)
            propNodes[post.id] = node
            let glass = GardenAssetLoader.findNamed(node, "LanternGlass")
            lighting.attachLamppost(to: node, bulbOffset: GardenReality.vec(post.bulbOffset), glass: glass)
        }
    }

    // MARK: - Companion camera, lock, wardrobe, ambience

    func zoomCamera(delta: Double) {
        cameraPose = GardenCamera.zoom(cameraPose, delta: delta)
        applyCamera(animated: false)
    }

    func zoomIn() { zoomCamera(delta: -GardenCamera.zoomStep) }
    func zoomOut() { zoomCamera(delta: GardenCamera.zoomStep) }

    func orbitCamera(deltaX: Double, deltaY: Double = 0) {
        cameraPose = GardenCamera.orbit(cameraPose, deltaX: deltaX, deltaY: deltaY, homeYaw: cameraHome.yaw)
        applyCamera(animated: false)
    }

    func resetCamera() {
        cameraPose = cameraHome
        applyCamera(animated: true)
    }

    func applyCameraPreset(_ preset: GardenCamera.Preset) {
        cameraPose = GardenCamera.apply(preset: preset, home: cameraHome, vera: veraWorldPosition)
        applyCamera(animated: true)
    }

    func handleSceneClick(hit entities: [Entity]) -> GardenClickTarget {
        for entity in entities {
            if cat.contains(entity) { return .cat }
            if containsVera(entity) { return .vera }
        }
        return .none
    }

    func petCat() {
        cat.pet()
        face.petReaction()
        ambienceEngine.playPurr()
        onToast?(GardenCat.petReaction().toast)
    }

    func applyLockAction(_ action: GardenClickMenu.Action) {
        switch action {
        case .emote(let id):
            playEmote(id, manual: true)
        case .lock(let spot):
            lock.lock(spot)
            applyLockSpot(spot, shouldWalk: true)
        case .stayPut:
            lock.stayPut()
            cancelAutonomousWork()
            userOverride = true
        case .resumeRoutine:
            lock.unlock()
            userOverride = false
            resumeRoutineAfterUserAction(previous: machine.snapshot.activity)
        }
    }

    func setSwayEnabled(_ on: Bool) {
        swayEnabled = on
        UserDefaults.standard.set(on, forKey: GardenSway.defaultsKey)
        updateSway()
    }

    func setShadingMode(_ next: GardenCelShading.Mode) {
        celShading.setMode(next, roots: [world])
    }

    func setDress(_ preset: GardenWardrobe.Preset) {
        dress = preset
        UserDefaults.standard.set(preset.rawValue, forKey: GardenWardrobe.defaultsKey)
        if character.dressPickerEnabled && outfit.supportsDressColorPresets { applyDress(preset) }
    }

    func setOutfit(_ next: GardenRoster.Outfit) {
        guard next.character == character, next != outfit else { return }
        let clip = currentClip
        let position = veraRoot.position
        let savedYaw = yaw
        outfit = next
        GardenRoster.persistOutfit(next, for: character)
        loadCharacter()
        veraRoot.position = position
        plantedPosition = position
        yaw = savedYaw
        veraRoot.orientation = GardenReality.yaw(savedYaw)
        play(clip: clipAnimations[clip] == nil ? "idle" : clip)
        if character.dressPickerEnabled && outfit.supportsDressColorPresets { applyDress(dress) }
        celShading.apply(to: [world])
    }

    func setCharacter(_ next: GardenRoster.Character) {
        guard next != character else { return }
        let clip = currentClip
        let position = veraRoot.position
        let savedYaw = yaw
        character = next
        outfit = GardenRoster.restoreOutfit(for: next)
        persistRoster()
        loadCharacter()
        veraRoot.position = position
        plantedPosition = position
        yaw = savedYaw
        veraRoot.orientation = GardenReality.yaw(savedYaw)
        play(clip: clipAnimations[clip] == nil ? "idle" : clip)
        if character.dressPickerEnabled && outfit.supportsDressColorPresets { applyDress(dress) }
        swapReadingProp()
        celShading.apply(to: [world])
    }

    func setStage(_ next: GardenRoster.Stage) {
        guard next != stage else { return }
        let waypoint = machine.snapshot.waypoint
        let clip = currentClip
        // Capture the furniture relationship BEFORE anything is torn down.
        let wasWalking = walkTimer != nil || pendingWalkWaypoint != nil
        let routineWasActive = routine.pending || routineWork != nil
        let anchorBefore = occupyAnchor
        let clipsBefore = [clip, restoreClip, machine.snapshot.clip]
        let heldTeacup = holdingTeacup
        let heldBook = holdingBook
        let positionBefore = (x: Double(veraRoot.position.x), z: Double(veraRoot.position.z))
        // Drop any in-flight walk, turn, approach, or one-shot aimed at the old
        // stage's anchors so nothing drags her back to the old coordinates.
        stopWalking(plant: false)
        cancelAutonomousWork()
        clipFinishWork?.cancel()
        clipFinishWork = nil
        sunriseActive = false
        cancelTeaSip()
        stopStandLock()
        stage = next
        persistRoster()
        clearStageNodes()
        layout = GardenAssetLoader.loadLayout(stage: stage) ?? layout
        cameraHome = GardenCamera.pose(from: layout.camera)
        cameraPose = cameraHome
        assembleStageProps()
        lighting.resetOutdoorLights()
        lighting.setIndoor(!stage.isOutdoor)
        placeOutdoorLightsIfNeeded()
        let placement = GardenStageSwitch.plan(
            occupyAnchor: anchorBefore,
            currentClip: clipsBefore[0],
            restoreClip: clipsBefore[1],
            snapshotClip: clipsBefore[2],
            position: positionBefore,
            waypoint: waypoint,
            newLayout: layout)
        switch placement {
        case .seat(let seat, let anchorID):
            if let anchor = layout.anchors[anchorID] {
                // Same convention as occupy(): root stays on the floor (y = 0);
                // the seated clip lowers the hips onto the cushion.
                occupyAnchor = anchorID
                veraRoot.position = SIMD3(Float(anchor.position.x), 0, Float(anchor.position.z))
                plantedPosition = veraRoot.position
                yaw = anchor.rotationY
                veraRoot.orientation = GardenReality.yaw(yaw)
                machine.noteStageRelocation(waypoint: seat.waypoint, clip: nil)
                var seatedClip = seat.clip
                if seat == .chair, clip == GardenTeaSip.clipID, clipAnimations[clip] != nil {
                    seatedClip = clip
                } else if clipAnimations[seat.clip] == nil {
                    seatedClip = clipAnimations[clip] == nil ? "idle" : clip
                }
                restoreClip = seat.clip
                play(clip: seatedClip)
                if seat == .chair, heldTeacup || machine.snapshot.teacupAttached {
                    attachTeacup()
                    scheduleTeaSipIfNeeded()
                }
                if seat == .lounge, heldBook || machine.snapshot.hold == .book {
                    pickBook()
                    setBook(open: true)
                }
            } else {
                standAfterStageSwitch(x: GardenStageSwitch.center(of: layout).x,
                                      z: GardenStageSwitch.center(of: layout).z)
            }
        case .stand(let x, let z, let center):
            let seatedOrBusy = anchorBefore != nil
                || GardenStageSwitch.seat(occupyAnchor: nil, clips: clipsBefore) != nil
                || GardenStageSwitch.isNonSeatInteraction(occupyAnchor: anchorBefore, clips: clipsBefore)
                || wasWalking
                || clip.hasPrefix("sit_")
            if seatedOrBusy {
                standAfterStageSwitch(x: x, z: z, waypoint: center ? "wp_center" : waypoint)
            } else {
                veraRoot.position = SIMD3(Float(x), 0, Float(z))
                plantedPosition = veraRoot.position
                if center { machine.noteStageRelocation(waypoint: "wp_center", clip: nil) }
                play(clip: clipAnimations[clip] == nil ? "idle" : clip)
            }
        }
        startStandLock()
        gestures.noteClipChanged()
        // Cancelling autonomous work above stopped the calm routine; restart it
        // from the pose she now holds so it keeps cycling on the new stage.
        if routineWasActive, machine.snapshot.activity == .roam, !userOverride, !lock.pausesRoutine {
            let seatedNow = GardenStageSwitch.seat(occupyAnchor: occupyAnchor, clips: [currentClip])
            switch seatedNow {
            case .chair: startRoutine(.sitTea)
            case .lounge: startRoutine(.sitLounge)
            case nil: startRoutine(.standAfterIdle)
            }
        }
        applyCamera(animated: true)
        applyAtmosphere(
            sample: GardenLighting.sample(hourValue: lighting.resolvedHour, mode: lighting.mode, evenLight: lighting.evenLight),
            evenLight: lighting.evenLight,
            animated: true)
        rain.apply(rain: stage.showsRainStreaks ? ambience.rain : 0, animated: true)
        apartmentFiller.setVisible(GardenApartmentFiller.isVisible(stage: stage))
        cloth.setBreeze(ambience.breeze, outdoor: stage.isOutdoor)
        celShading.apply(to: [world])
    }

    /// Stage switch fallback: detach from any furniture, put held props back on
    /// the new stage, and stand idle on the floor.
    private func standAfterStageSwitch(x: Double, z: Double, waypoint: String = "wp_center") {
        occupyAnchor = nil
        if machine.snapshot.teacupAttached || machine.snapshot.hold != .none
            || machine.snapshot.clip.hasPrefix("sit_") || holdingTeacup || holdingBook {
            run(machine.standFromSeat())
        }
        holdingTeacup = false
        holdingBook = false
        releaseTeacup()
        releaseBook()
        veraRoot.position = SIMD3(Float(x), 0, Float(z))
        plantedPosition = veraRoot.position
        machine.noteStageRelocation(waypoint: waypoint, clip: "idle")
        restoreClip = "idle"
        play(clip: "idle")
    }

    func setSpeaking(_ on: Bool) {
        speaking = on
        face.setSpeaking(on)
        gestures.setSpeaking(on)
        pipEye.setSpeaking(on)
        if !on {
            face.setFormants(.zero)
            face.setSpeech(level: 0, snippet: "")
            pipEye.setSpeech(level: 0)
        }
    }

    nonisolated func feedSpeechPCM(_ buffer: AVAudioPCMBuffer) {
        gestures.feedSpeechPCM(buffer)
    }

    private func tickGestures(deltaTime: Double) {
        let isSeated = currentClip.hasPrefix("sit_") || occupyAnchor != nil
        let canGesture = walkTimer == nil && currentClip != "walk" && !sippingTea && !sunriseActive
        gestures.tick(
            deltaTime: deltaTime,
            isSeated: isSeated,
            canGesture: canGesture,
            plantedPosition: plantedPosition,
            yaw: yaw,
            pausePlayback: { [weak self] in self?.playback?.pause() },
            resumePlayback: { [weak self] in self?.playback?.resume() }
        )
    }

    func setSpeech(level: Float, snippet: String) {
        face.setSpeech(level: level, snippet: snippet)
        pipEye.setSpeech(level: level)
    }

    func setFormants(_ weights: FormantWeights) {
        face.setFormants(weights)
        pipEye.setFormants(weights)
    }

    static let lookUpOnTypingKey = "veraCity.voice.lookUpOnTyping"

    var lookUpOnTypingEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.lookUpOnTypingKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.lookUpOnTypingKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.lookUpOnTypingKey)
            if !newValue { attentionUntil = Date() }
        }
    }

    var formantLipSyncEnabled: Bool {
        get { face.formantLipSyncEnabled }
        set { face.formantLipSyncEnabled = newValue }
    }

    var talkingGesturesEnabled: Bool {
        get { gestures.isEnabled }
        set { gestures.isEnabled = newValue }
    }

    /// Chat typing: look up toward the camera. No mouse-cursor tracking.
    func noteTyping() {
        guard lookUpOnTypingEnabled else { return }
        attentionUntil = Date().addingTimeInterval(2.6)
    }

    func endTypingAttention() {
        attentionUntil = Date()
    }

    private func startAttention() {
        attentionTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            GardenActor.onMain { self?.tickAttention() }
        }
        RunLoop.main.add(timer, forMode: .common)
        attentionTimer = timer
    }

    private func tickAttention() {
        pipEye.tick()
        guard !gestures.isOverridingPose else { return }
        let want: Float = Date() < attentionUntil ? 1 : 0
        lookAmount += (want - lookAmount) * 0.16
        if lookAmount < 0.01, want == 0 {
            lookAmount = 0
            return
        }
        let neckPitch = -0.10 * lookAmount
        let headPitch = -0.16 * lookAmount
        if let neckJoint {
            neckJoint.orientation = neckJoint.orientation * simd_quatf(angle: neckPitch, axis: SIMD3<Float>(1, 0, 0))
        }
        if let headJoint {
            headJoint.orientation = headJoint.orientation * simd_quatf(angle: headPitch, axis: SIMD3<Float>(1, 0, 0))
        }
    }

    private func persistRoster() {
        GardenRoster.persist(GardenRoster.Selection(character: character, stage: stage))
    }

    private func swapReadingProp() {
        let rest = layout.anchors["book_rest"] ?? layout.anchors["tablet_rest"]
        if let oldBook = bookNode {
            celShading.clearCache(under: oldBook)
            oldBook.removeFromParent()
        }
        let node = GardenAssetLoader.loadEntity(asset: character.readingPropFile) {
            GardenAssetLoader.placeholderProp(id: character.readingPropID)
        }
        node.name = character.readingPropID
        if let rest {
            node.position = GardenReality.vec(rest.position)
            node.orientation = GardenReality.yaw(rest.rotationY)
            node.scale = SIMD3(repeating: Float(rest.scale))
        }
        world.addChild(node)
        bookNode = node
        propNodes["prop_hinged_book"] = node
        propNodes[character.readingPropID] = node
        if machine.snapshot.hold == .book || machine.snapshot.clip == "sit_lounge_read" {
            pickBook()
            setBook(open: true)
        }
        celShading.apply(to: [node])
    }

    private func clearStageNodes() {
        for (_, node) in propNodes {
            celShading.clearCache(under: node)
            node.removeFromParent()
        }
        propNodes.removeAll()
        teacupNode = nil
        bookNode = nil
        for id in ["lamp_west", "lamp_east", "lamp_back", GardenLantern.propID] {
            if let item = world.findEntity(named: id) {
                celShading.clearCache(under: item)
                item.removeFromParent()
            }
        }
    }

    private func placeOutdoorLightsIfNeeded() {
        guard stage.showsLanterns else { return }
        placeTrellisLantern()
        placeGardenLampposts()
    }

    private func applyAtmosphere(sample: GardenLighting.Sample, evenLight: Bool, animated: Bool) {
        if stage.showsFireflies {
            fireflies.apply(sample: sample, evenLight: evenLight, animated: animated)
        } else {
            fireflies.apply(sample: sample, evenLight: true, animated: animated)
        }
        if stage.showsDayLife {
            daytimeLife.apply(sample: sample, evenLight: evenLight, animated: animated)
        } else {
            GardenReality.setOpacity(daytimeLife.root, 0)
            daytimeLife.root.isEnabled = false
        }
        rain.apply(rain: stage.showsRainStreaks ? ambience.rain : 0, animated: animated)
    }

    func setCatVisible(_ on: Bool) {
        catVisible = on
        UserDefaults.standard.set(on, forKey: GardenCat.defaultsKey)
        cat.setVisible(on)
    }

    func setAmbienceRain(_ value: Double) {
        ambience.setRain(value)
        persistAmbience()
        rain.apply(rain: ambience.rain, animated: true)
        refreshAmbience()
    }

    func setAmbienceBreeze(_ value: Double) {
        ambience.setBreeze(value)
        persistAmbience()
        cloth.setBreeze(ambience.breeze, outdoor: stage.isOutdoor)
        refreshAmbience()
    }

    func setAmbienceWildlife(_ value: Double) {
        ambience.setWildlife(value)
        persistAmbience()
        refreshAmbience()
    }

    private func restoreCompanionPreferences() {
        if UserDefaults.standard.object(forKey: GardenSway.defaultsKey) != nil {
            swayEnabled = UserDefaults.standard.bool(forKey: GardenSway.defaultsKey)
        }
        dress = GardenWardrobe.preset(raw: UserDefaults.standard.string(forKey: GardenWardrobe.defaultsKey))
        outfit = GardenRoster.restoreOutfit(for: character)
        if UserDefaults.standard.object(forKey: GardenCat.defaultsKey) != nil {
            catVisible = UserDefaults.standard.bool(forKey: GardenCat.defaultsKey)
        }
        ambience.rain = GardenAmbience.clampLevel(UserDefaults.standard.double(forKey: GardenAmbience.rainKey))
        ambience.breeze = GardenAmbience.clampLevel(UserDefaults.standard.double(forKey: GardenAmbience.breezeKey))
        ambience.wildlife = GardenAmbience.clampLevel(UserDefaults.standard.double(forKey: GardenAmbience.wildlifeKey))
    }

    private func persistAmbience() {
        UserDefaults.standard.set(ambience.rain, forKey: GardenAmbience.rainKey)
        UserDefaults.standard.set(ambience.breeze, forKey: GardenAmbience.breezeKey)
        UserDefaults.standard.set(ambience.wildlife, forKey: GardenAmbience.wildlifeKey)
    }

    private func refreshAmbience() {
        ambienceEngine.apply(ambience, hour: lighting.resolvedHour, evenLight: lighting.evenLight)
    }

    private func applyCamera(animated: Bool) {
        cameraPose = GardenCamera.follow(cameraPose, vera: veraWorldPosition)
        let position = GardenCamera.position(of: cameraPose)
        cameraLerp?.invalidate()
        cameraLerp = nil
        let apply = { [weak self] in
            guard let self else { return }
            self.cameraEntity.look(
                at: GardenReality.vec(self.cameraPose.lookAt),
                from: GardenReality.vec(position),
                relativeTo: nil)
            self.cameraEntity.camera.fieldOfViewInDegrees = Float(self.cameraPose.fovDegrees)
        }
        if !animated {
            apply()
            return
        }
        let startPos = cameraEntity.position
        let startLook = GardenReality.vec(cameraPose.lookAt)
        let endPos = GardenReality.vec(position)
        let started = Date()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
            GardenActor.onMain {
                guard let self else { timer.invalidate(); return }
                let t = min(1, Date().timeIntervalSince(started) / 0.55)
                let eased = Float(t * t * (3 - 2 * t))
                let pos = startPos + (endPos - startPos) * eased
                self.cameraEntity.look(at: startLook, from: pos, relativeTo: nil)
                self.cameraEntity.camera.fieldOfViewInDegrees = Float(self.cameraPose.fovDegrees)
                if t >= 1 { timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        cameraLerp = timer
    }

    private func followCameraIfNeeded() {
        guard cameraPose.followVera else { return }
        applyCamera(animated: false)
    }

    private func applyLockSpot(_ spot: GardenLock.Spot, shouldWalk: Bool) {
        cancelAutonomousWork()
        cancelTeaSip()
        userOverride = true
        if spot == .here {
            return
        }
        if shouldWalk, let waypoint = spot.waypoint {
            if machine.snapshot.clip == "sit_chair_tea" || machine.snapshot.clip == "sit_lounge_read" {
                run(machine.standFromSeat())
            }
            machine.noteRoam(to: machine.snapshot.waypoint)
            walk(to: waypoint)
            return
        }
        settleLockedSpot()
    }

    private func settleLockedSpot() {
        guard let spot = lock.spot, spot != .here else {
            play(clip: "idle")
            return
        }
        switch spot {
        case .teaChair:
            run(machine.beginRoutineTeaSit())
            scheduleTeaSipIfNeeded()
        case .chaiseLounge:
            run(machine.beginRoutineLoungeSit())
        case .vintageRadio:
            if let anchor = layout.anchors["radio_stand"] {
                occupy("radio_stand")
                veraRoot.position = SIMD3(Float(anchor.position.x), 0, Float(anchor.position.z))
            }
            play(clip: "idle")
        case .center:
            if let point = layout.waypoints["wp_center"]?.position {
                veraRoot.position = SIMD3(Float(point.x), 0, Float(point.z))
                plantedPosition = veraRoot.position
            }
            play(clip: "idle")
        case .here:
            break
        }
    }

    private func updateSway() {
        let standing = machine.snapshot.activity == .roam
            && walkTimer == nil
            && (currentClip == "idle" || currentClip == GardenSway.clipID)
        let context = GardenSway.Context(
            enabled: swayEnabled,
            musicPlaying: lastIntent.musicPlaying,
            standingIdle: standing,
            lockedToChair: lock.locksToChair,
            focusActive: lastIntent.focusActive,
            chatting: lastIntent.chatting || lastIntent.listening,
            clipAvailable: clipAnimations[GardenSway.clipID] != nil)
        if GardenSway.shouldSway(context) {
            if currentClip != GardenSway.clipID {
                play(clip: GardenSway.clip(available: context.clipAvailable))
            }
        } else if currentClip == GardenSway.clipID {
            play(clip: "idle")
        }
    }

    private func scheduleTeaSipIfNeeded() {
        let available = clipAnimations[GardenTeaSip.clipID] != nil
        guard GardenTeaSip.shouldSchedule(clip: currentClip, sipping: sippingTea, clipAvailable: available) else {
            return
        }
        teaSipWork?.cancel()
        teaSipPick += 1
        let delay = GardenTeaSip.delay(pick: teaSipPick)
        let work = DispatchWorkItem { [weak self] in
            self?.playTeaSip()
        }
        teaSipWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func playTeaSip() {
        guard currentClip == GardenTeaSip.restClip, clipAnimations[GardenTeaSip.clipID] != nil else { return }
        sippingTea = true
        restoreClip = GardenTeaSip.restClip
        play(clip: GardenTeaSip.clipID)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.sippingTea = false
            if self.currentClip == GardenTeaSip.clipID {
                self.play(clip: GardenTeaSip.restClip)
            }
        }
        teaSipWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + GardenTeaSip.wallDuration(), execute: work)
    }

    private func cancelTeaSip() {
        teaSipWork?.cancel()
        teaSipWork = nil
        sippingTea = false
    }

    private func applyDress(_ preset: GardenWardrobe.Preset) {
        let wasCel = celShading.mode == .cel
        if wasCel { celShading.setTemporaryPBR(on: veraRoot) }
        defer { if wasCel { celShading.refreshMaterials(under: veraRoot) } }
        let vroidDress = GardenAssetLoader.hasVRoidDress(veraRoot)
        GardenAssetLoader.walk(veraRoot) { entity in
            guard var model = entity.components[ModelComponent.self] else { return }
            let label = entity.name.lowercased()
            if vroidDress {
                guard GardenAssetLoader.isVRoidDressEntity(entity) else { return }
            } else {
                let dressLike = label.contains("dress") || label.contains("cloth")
                    || label.contains("outfit") || label.contains("body")
                    || label.isEmpty
                guard dressLike, !label.contains("head") else { return }
            }
            let key = ObjectIdentifier(entity)
            if self.originalDressMaterials[key] == nil {
                self.originalDressMaterials[key] = model.materials
            }
            if preset == .classicCream {
                if let original = self.originalDressMaterials[key] {
                    model.materials = original
                    entity.components.set(model)
                }
                return
            }
            model.materials = model.materials.map { material in
                var pbr = GardenAssetLoader.asPBR(material)
                let rgb = preset.fallbackRGB
                if vroidDress {
                    // Replace the cream cotton outright. A tint on top of the
                    // baked texture stayed nearly cream in the live walkthrough.
                    pbr.baseColor = .init(tint: GardenReality.color(rgb))
                } else if let file = preset.textureFile,
                   let root = GardenAssetLoader.resourceRoot(),
                   let url = GardenAssetPaths.resolveTexture(file, root: root),
                   let texture = try? TextureResource.load(contentsOf: url) {
                    pbr.baseColor = .init(tint: .white, texture: .init(texture))
                } else {
                    pbr.baseColor = .init(tint: GardenReality.color(rgb))
                }
                pbr.roughness = .init(floatLiteral: 1)
                pbr.metallic = .init(floatLiteral: 0)
                pbr.faceCulling = .none
                return pbr
            }
            entity.components.set(model)
        }
    }

    private func containsVera(_ entity: Entity) -> Bool {
        var current: Entity? = entity
        while let item = current {
            if item === veraRoot || GardenRoster.Character.allCases.contains(where: { $0.menuTitle == item.name }) { return true }
            current = item.parent
        }
        return false
    }
}

enum GardenClickTarget {
    case none, vera, cat
}
