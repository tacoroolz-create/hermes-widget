import AppKit
import SceneKit

/// Assembles the tea garden, plays Vera's clips, and walks her along the
/// waypoint graph. All SceneKit mutation stays on the main actor.
final class GardenSceneController {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    let lighting = GardenLightingController()
    let fireflies = GardenFireflyController()
    let daytimeLife = GardenDayLifeController()
    let rain = GardenRainController()
    let cat = GardenCatController()
    let apartmentFiller = GardenApartmentFillerController()
    let ambienceEngine = GardenAmbienceEngine()
    private(set) var layout: GardenLayout
    private(set) var cameraPose: GardenCamera.Pose
    private var cameraHome: GardenCamera.Pose
    private(set) var lock = GardenLock()
    private(set) var ambience = GardenAmbience()
    private(set) var swayEnabled = GardenSway.defaultOn
    private(set) var dress = GardenWardrobe.Preset.classicCream
    private(set) var catVisible = GardenCat.defaultVisible
    private(set) var character = GardenRoster.Character.vera
    private(set) var stage = GardenRoster.Stage.teaGarden
    private var originalDressContents: [ObjectIdentifier: Any] = [:]
    private var teaSipWork: DispatchWorkItem?
    private var teaSipPick = 0
    private var sippingTea = false
    private var lastIntent = GardenIntent()
    var onToast: ((String) -> Void)?
    var veraWorldPosition: GardenVec3 {
        GardenVec3(x: Double(veraRoot.position.x), y: 0, z: Double(veraRoot.position.z))
    }
    private var machine = GardenStateMachine()
    private let veraRoot = SCNNode()
    private var clipPlayers: [String: [SCNAnimationPlayer]] = [:]
    private var currentClip = "idle"
    private var propNodes: [String: SCNNode] = [:]
    private var teacupNode: SCNNode?
    private var bookNode: SCNNode?
    private var rightHand: SCNNode?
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
    private var plantedPosition = SCNVector3Zero
    private var importedRoot: SCNNode?
    private var importedRootRest = SCNVector3Zero
    var onSnapshot: ((GardenSnapshot) -> Void)?

    var snapshot: GardenSnapshot { machine.snapshot }

    init() {
        let selection = GardenRoster.restore()
        character = selection.character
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

    func apply(intent: GardenIntent) {
        lastIntent = intent
        let previous = machine.snapshot.activity
        let cues = machine.apply(intent)
        let activity = machine.snapshot.activity
        if activity != .roam {
            userOverride = true
            cancelAutonomousWork()
            cancelTeaSip()
        } else if previous != .roam {
            userOverride = false
        }
        run(cues)
        lighting.setMusicPlaying(intent.musicPlaying)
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
        guard GardenEmotes.emoteIDs.contains(id) || id == GardenEmotes.fallbackIdle.id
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
            playOneShot(clipPlayers[GardenSway.clipID] == nil ? "idle" : GardenSway.clipID)
            return
        }
        playOneShot(id)
    }

    func playExpression(_ expression: String) {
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
        let radio = layout.prop(id: "prop_vintage_radio")?.position
            ?? GardenVec3(x: -1.77, y: 0.72, z: -0.47)
        let cam = SCNCamera()
        cam.fieldOfView = CGFloat(layout.camera.fovDegrees)
        cam.zNear = 0.05
        cam.zFar = 80
        cam.wantsHDR = GardenLighting.wantsHDR
        cam.wantsExposureAdaptation = GardenLighting.wantsExposureAdaptation
        cameraNode.camera = cam
        lighting.onSample = { [weak self] sample, evenLight in
            self?.applyAtmosphere(sample: sample, evenLight: evenLight, animated: true)
            self?.refreshAmbience()
        }
        lighting.attach(to: scene, radioPosition: radio, camera: cam)
        lighting.setIndoor(!stage.isOutdoor)
        placeOutdoorLightsIfNeeded()
        scene.rootNode.addChildNode(fireflies.root)
        scene.rootNode.addChildNode(daytimeLife.root)
        scene.rootNode.addChildNode(rain.root)
        scene.rootNode.addChildNode(apartmentFiller.root)
        apartmentFiller.setVisible(GardenApartmentFiller.isVisible(stage: stage))
        if cat.assetPresent {
            scene.rootNode.addChildNode(cat.root)
        }
        cat.setVisible(catVisible)
        let now = Date()
        let hour = Calendar.current.component(.hour, from: now)
        let minute = Calendar.current.component(.minute, from: now)
        let sample = GardenLighting.sample(
            hour: hour, minute: minute, mode: lighting.mode, evenLight: lighting.evenLight)
        applyAtmosphere(sample: sample, evenLight: lighting.evenLight, animated: false)
        applyCamera(animated: false)
        cameraNode.name = "GardenCamera"
        scene.rootNode.addChildNode(cameraNode)

        veraRoot.position = SCNVector3(layout.veraPosition.x, 0, layout.veraPosition.z)
        plantedPosition = veraRoot.position
        yaw = layout.veraRotationY
        veraRoot.eulerAngles = SCNVector3(0, yaw, 0)
        play(clip: "idle")
        if character.dressPickerEnabled { applyDress(dress) }
        rain.apply(rain: stage.showsRainStreaks ? ambience.rain : 0, animated: false)
        refreshAmbience()
        startRoutine(.standCenter)
    }

    private func assembleStageProps() {
        for prop in layout.props {
            let reading = prop.id == "prop_hinged_book" || prop.id == "prop_tablet"
            let asset = reading ? character.readingPropFile : prop.asset
            let propID = reading ? character.readingPropID : prop.id
            let node = GardenAssetLoader.loadNode(asset: asset) {
                GardenAssetLoader.placeholderProp(id: propID)
            }
            node.name = propID
            node.position = scn(prop.position)
            node.eulerAngles = SCNVector3(0, prop.rotationY, 0)
            node.scale = SCNVector3(prop.scale, prop.scale, prop.scale)
            scene.rootNode.addChildNode(node)
            propNodes[prop.id] = node
            propNodes[propID] = node
            if prop.id == "prop_teacup" { teacupNode = node }
            if reading { bookNode = node }
        }
        if layout.props.isEmpty {
            let stageNode = GardenAssetLoader.placeholderProp(id: "garden_stage")
            scene.rootNode.addChildNode(stageNode)
        }
    }

    private func loadVera() {
        loadCharacter()
    }

    private func loadCharacter() {
        veraRoot.name = character.menuTitle
        clipPlayers.removeAll()
        originalDressContents.removeAll()
        veraRoot.childNodes.forEach { $0.removeFromParentNode() }
        let idleAsset = GardenRoster.idleAsset(character: character)
        let idle = GardenAssetLoader.loadNode(asset: idleAsset) {
            GardenAssetLoader.placeholderVera()
        }
        GardenAssetLoader.sanitizeCharacterMaterials(idle)
        for child in idle.childNodes { veraRoot.addChildNode(child) }
        if veraRoot.childNodes.isEmpty { veraRoot.addChildNode(idle) }
        importedRoot = veraRoot.childNodes.first
        importedRootRest = importedRoot?.position ?? SCNVector3Zero
        if veraRoot.parent == nil {
            scene.rootNode.addChildNode(veraRoot)
        }

        attachPlayers(from: veraRoot, clip: "idle")
        var others: [(String, String)] = [
            ("walk", "vera_walk.usdz"),
            ("sit_chair_tea", "vera_sit_chair_tea.usdz"),
            ("turn_radio", "vera_turn_radio.usdz"),
            ("sit_lounge_read", "vera_sit_lounge_read.usdz"),
            ("stretch", "vera_stretch.usdz"),
        ]
        for clip in GardenEmotes.idleMovements + GardenEmotes.emotes
            + [GardenEmotes.sunriseSalutation, GardenEmotes.teaSip] {
            others.append((clip.id, clip.file))
        }
        for (clip, file) in others {
            let resolved = GardenRoster.clipFile(character: character, veraFile: file)
            guard let root = GardenAssetLoader.resourceRoot(),
                  let url = GardenAssetPaths.resolveUSDZ(resolved, root: root),
                  let loaded = try? SCNScene(url: url, options: [.checkConsistency: false])
            else { continue }
            GardenAssetLoader.walk(loaded.rootNode) { source in
                for key in source.animationKeys {
                    guard let player = source.animationPlayer(forKey: key),
                          let name = source.name,
                          let target = self.veraRoot.childNode(withName: name, recursively: true)
                    else { continue }
                    target.addAnimationPlayer(player, forKey: "\(clip)_\(key)")
                    self.clipPlayers[clip, default: []].append(player)
                }
            }
        }
        for (clip, players) in clipPlayers {
            for player in players {
                player.animation.repeatCount = GardenEmotes.loops(clip) ? .greatestFiniteMagnitude : 1
                player.animation.isRemovedOnCompletion = false
                player.animation.blendInDuration = GardenRoutine.crossfadeDuration
                player.animation.blendOutDuration = GardenRoutine.crossfadeDuration
                player.animation.usesSceneTimeBase = false
                player.speed = CGFloat(GardenEmotes.speed(of: clip))
                player.play()
                player.blendFactor = 0
            }
        }
        for player in clipPlayers["idle"] ?? [] { player.blendFactor = 1 }
        rightHand = GardenAssetLoader.findRightHand(veraRoot)
    }

    private func attachPlayers(from root: SCNNode, clip: String) {
        GardenAssetLoader.walk(root) { node in
            for key in node.animationKeys {
                if let player = node.animationPlayer(forKey: key) {
                    self.clipPlayers[clip, default: []].append(player)
                }
            }
        }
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
            self?.stepWalk()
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
            veraRoot.position = SCNVector3(target.x, 0, target.z)
            plantedPosition = veraRoot.position
            walkIndex += 1
            if walkIndex >= walkPath.count { finishWalk() }
            return
        }
        let t = step / dist
        let next = here.lerp(to: target, t: t)
        let desiredYaw = here.yaw(toward: target)
        yaw = GardenMath.lerpAngle(from: yaw, to: desiredYaw, t: 0.25)
        veraRoot.position = SCNVector3(next.x, 0, next.z)
        plantedPosition = veraRoot.position
        veraRoot.eulerAngles = SCNVector3(0, yaw, 0)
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
        veraRoot.position = SCNVector3(anchor.position.x, 0, anchor.position.z)
        plantedPosition = veraRoot.position
        turn(toYaw: anchor.rotationY, then: nil)
        lockStanding()
    }

    private func play(clip: String) {
        currentClip = clip
        if GardenLocomotion.shouldCancelWalk(playing: clip) {
            stopWalking(plant: true)
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = GardenRoutine.crossfadeDuration
        for (name, players) in clipPlayers {
            let on: CGFloat = name == clip ? 1 : 0
            for player in players {
                player.speed = CGFloat(GardenEmotes.speed(of: name, sunrise: sunriseActive))
                if on == 1 && !GardenEmotes.loops(name) {
                    player.stop()
                    player.play()
                }
                player.blendFactor = on
            }
        }
        SCNTransaction.commit()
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
        let sequence = GardenEmotes.sequence(for: "sunrise", available: Array(clipPlayers.keys))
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
        var planted = plantedPosition
        planted.y = 0
        veraRoot.position = planted
        importedRoot?.position = importedRootRest
        var euler = veraRoot.eulerAngles
        euler.x = 0
        euler.z = 0
        veraRoot.eulerAngles = euler
    }

    private func startStandLock() {
        standLockTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard GardenLocomotion.shouldCancelWalk(playing: self.currentClip) else { return }
            self.lockStanding()
        }
        RunLoop.main.add(timer, forMode: .common)
        standLockTimer = timer
    }

    private func stopStandLock() {
        standLockTimer?.invalidate()
        standLockTimer = nil
        plantedPosition = SCNVector3(veraRoot.position.x, 0, veraRoot.position.z)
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
    private let palmOffset = SCNVector3(-0.0723, 0.110, -0.0270)
    private let palmEuler = SCNVector3(CGFloat.pi / 2, 0, 0)

    private func attachTeacup() {
        guard let cup = teacupNode, let hand = rightHand else { return }
        cup.removeFromParentNode()
        cup.position = palmOffset
        cup.eulerAngles = palmEuler
        if let rest = layout.anchors["teacup_rest"] {
            cup.scale = SCNVector3(rest.scale, rest.scale, rest.scale)
        }
        hand.addChildNode(cup)
    }

    private func releaseTeacup() {
        guard let cup = teacupNode, let rest = layout.anchors["teacup_rest"] else { return }
        cup.removeFromParentNode()
        cup.position = scn(rest.position)
        cup.eulerAngles = SCNVector3(0, rest.rotationY, 0)
        cup.scale = SCNVector3(rest.scale, rest.scale, rest.scale)
        scene.rootNode.addChildNode(cup)
    }

    private func pickBook() {
        guard let book = bookNode, let lounge = layout.anchors["lounge_seat"] else { return }
        book.removeFromParentNode()
        book.position = SCNVector3(lounge.position.x, lounge.position.y + 0.18, lounge.position.z + 0.28)
        book.eulerAngles = SCNVector3(-0.4, 0, 0)
        scene.rootNode.addChildNode(book)
    }

    private func releaseBook() {
        guard let book = bookNode,
              let rest = layout.anchors["book_rest"] ?? layout.anchors["tablet_rest"] else { return }
        setBook(open: false)
        book.removeFromParentNode()
        book.position = scn(rest.position)
        book.eulerAngles = SCNVector3(0, rest.rotationY, 0)
        book.scale = SCNVector3(rest.scale, rest.scale, rest.scale)
        scene.rootNode.addChildNode(book)
    }

    private func setBook(open: Bool) {
        guard character.usesBookHinge, let book = bookNode else { return }
        let left = book.childNode(withName: "BookHalf_Left", recursively: true)
        let right = book.childNode(withName: "BookHalf_Right", recursively: true)
        let angle: CGFloat = open ? 1.15 : 0
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.45
        left?.eulerAngles = SCNVector3(0, 0, angle)
        right?.eulerAngles = SCNVector3(0, 0, -angle)
        SCNTransaction.commit()
    }

    // MARK: - Calm routine

    private func cancelAutonomousWork() {
        routine.cancel()
        routineWork?.cancel()
        routineWork = nil
        cancelTurn()
    }

    private func cancelTurn() {
        turnWork?.cancel()
        turnWork = nil
        veraRoot.removeAction(forKey: "calmTurn")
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
                    veraRoot.position = SCNVector3(point.x, 0, point.z)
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
                playOneShot("look_around")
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
            self.playOneShot("look_around")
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
            veraRoot.position = SCNVector3(point.x, 0, point.z)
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
        let delta = abs(GardenMath.shortestAngle(from: yaw, to: desired))
        yaw = desired
        if delta < 0.04 {
            veraRoot.eulerAngles = SCNVector3(0, desired, 0)
            then?()
            return
        }
        let action = SCNAction.rotateTo(
            x: 0, y: CGFloat(desired), z: 0,
            duration: GardenRoutine.turnDuration,
            usesShortestUnitArc: true)
        action.timingMode = .easeInEaseOut
        veraRoot.runAction(action, forKey: "calmTurn")
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.turnWork = nil
            self.veraRoot.eulerAngles = SCNVector3(0, desired, 0)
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
            let node = GardenAssetLoader.loadNode(asset: "prop_trellis_lantern.usdz") {
                SCNNode()
            }
            node.name = GardenLantern.propID
            scene.rootNode.addChildNode(node)
            propNodes[GardenLantern.propID] = node
            lanternNode = node
        }
        let host = lanternNode ?? {
            let placeholder = SCNNode()
            placeholder.name = GardenLantern.propID
            scene.rootNode.addChildNode(placeholder)
            propNodes[GardenLantern.propID] = placeholder
            return placeholder
        }()
        host.position = scn(position)
        host.eulerAngles = SCNVector3(0, layout.anchors[GardenLantern.anchorID]?.rotationY ?? 0, 0)
        let scale = layout.anchors[GardenLantern.anchorID]?.scale
            ?? layout.prop(id: GardenLantern.propID)?.scale
            ?? 1
        host.scale = SCNVector3(scale, scale, scale)
        GardenAssetLoader.stripEmbeddedLights(host)
        let glass = host.childNode(withName: "LanternGlass", recursively: true)
        lighting.attachTrellisLantern(to: host, bulbOffset: scn(bulb), glass: glass)
    }

    private func placeGardenLampposts() {
        let posts = layout.lampposts.isEmpty ? GardenLayout.fallbackLampposts : layout.lampposts
        for post in posts {
            let node: SCNNode
            if let root = GardenAssetLoader.resourceRoot(),
               GardenAssetPaths.resolveUSDZ("prop_garden_lamppost.usdz", root: root) != nil {
                node = GardenAssetLoader.loadNode(asset: "prop_garden_lamppost.usdz") {
                    GardenAssetLoader.placeholderProp(id: post.id)
                }
            } else {
                node = GardenAssetLoader.placeholderProp(id: post.id)
            }
            node.name = post.id
            node.position = scn(post.position)
            node.eulerAngles = SCNVector3(0, post.rotationY, 0)
            node.scale = SCNVector3(post.scale, post.scale, post.scale)
            GardenAssetLoader.stripEmbeddedLights(node)
            scene.rootNode.addChildNode(node)
            propNodes[post.id] = node
            let glass = node.childNode(withName: "LanternGlass", recursively: true)
            lighting.attachLamppost(to: node, bulbOffset: scn(post.bulbOffset), glass: glass)
        }
    }

    private func scn(_ v: GardenVec3) -> SCNVector3 {
        SCNVector3(v.x, v.y, v.z)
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

    func handleSceneClick(hit nodes: [SCNNode]) -> GardenClickTarget {
        for node in nodes {
            if cat.contains(node) { return .cat }
            if containsVera(node) { return .vera }
        }
        return .none
    }

    func petCat() {
        cat.pet()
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

    func setDress(_ preset: GardenWardrobe.Preset) {
        dress = preset
        UserDefaults.standard.set(preset.rawValue, forKey: GardenWardrobe.defaultsKey)
        if character.dressPickerEnabled { applyDress(preset) }
    }

    func setCharacter(_ next: GardenRoster.Character) {
        guard next != character else { return }
        let clip = currentClip
        let position = veraRoot.position
        let savedYaw = yaw
        character = next
        persistRoster()
        loadCharacter()
        veraRoot.position = position
        plantedPosition = position
        yaw = savedYaw
        veraRoot.eulerAngles = SCNVector3(0, savedYaw, 0)
        play(clip: clipPlayers[clip] == nil ? "idle" : clip)
        if character.dressPickerEnabled { applyDress(dress) }
        swapReadingProp()
    }

    func setStage(_ next: GardenRoster.Stage) {
        guard next != stage else { return }
        let waypoint = machine.snapshot.waypoint
        let clip = currentClip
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
        if let point = layout.waypoints[waypoint]?.position ?? layout.waypoints["wp_center"]?.position {
            veraRoot.position = SCNVector3(point.x, 0, point.z)
            plantedPosition = veraRoot.position
        }
        play(clip: clipPlayers[clip] == nil ? "idle" : clip)
        applyCamera(animated: true)
        applyAtmosphere(
            sample: GardenLighting.sample(hourValue: lighting.resolvedHour, mode: lighting.mode, evenLight: lighting.evenLight),
            evenLight: lighting.evenLight,
            animated: true)
        rain.apply(rain: stage.showsRainStreaks ? ambience.rain : 0, animated: true)
        apartmentFiller.setVisible(GardenApartmentFiller.isVisible(stage: stage))
    }

    private func persistRoster() {
        GardenRoster.persist(GardenRoster.Selection(character: character, stage: stage))
    }

    private func swapReadingProp() {
        let rest = layout.anchors["book_rest"] ?? layout.anchors["tablet_rest"]
        bookNode?.removeFromParentNode()
        let node = GardenAssetLoader.loadNode(asset: character.readingPropFile) {
            GardenAssetLoader.placeholderProp(id: character.readingPropID)
        }
        node.name = character.readingPropID
        if let rest {
            node.position = scn(rest.position)
            node.eulerAngles = SCNVector3(0, rest.rotationY, 0)
            node.scale = SCNVector3(rest.scale, rest.scale, rest.scale)
        }
        scene.rootNode.addChildNode(node)
        bookNode = node
        propNodes["prop_hinged_book"] = node
        propNodes[character.readingPropID] = node
        if machine.snapshot.hold == .book || machine.snapshot.clip == "sit_lounge_read" {
            pickBook()
            setBook(open: true)
        }
    }

    private func clearStageNodes() {
        for (_, node) in propNodes {
            node.removeFromParentNode()
        }
        propNodes.removeAll()
        teacupNode = nil
        bookNode = nil
        for id in ["lamp_west", "lamp_east", "lamp_back", GardenLantern.propID] {
            scene.rootNode.childNode(withName: id, recursively: false)?.removeFromParentNode()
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
            daytimeLife.root.opacity = 0
            daytimeLife.root.isHidden = true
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
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.55 : 0
        cameraNode.position = scn(position)
        cameraNode.look(at: scn(cameraPose.lookAt))
        cameraNode.camera?.fieldOfView = CGFloat(cameraPose.fovDegrees)
        SCNTransaction.commit()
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
                veraRoot.position = SCNVector3(anchor.position.x, 0, anchor.position.z)
            }
            play(clip: "idle")
        case .center:
            if let point = layout.waypoints["wp_center"]?.position {
                veraRoot.position = SCNVector3(point.x, 0, point.z)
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
            clipAvailable: clipPlayers[GardenSway.clipID] != nil)
        if GardenSway.shouldSway(context) {
            if currentClip != GardenSway.clipID {
                play(clip: GardenSway.clip(available: context.clipAvailable))
            }
        } else if currentClip == GardenSway.clipID {
            play(clip: "idle")
        }
    }

    private func scheduleTeaSipIfNeeded() {
        let available = clipPlayers[GardenTeaSip.clipID] != nil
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
        guard currentClip == GardenTeaSip.restClip, clipPlayers[GardenTeaSip.clipID] != nil else { return }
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
        GardenAssetLoader.walk(veraRoot) { node in
            guard let materials = node.geometry?.materials else { return }
            let label = (node.name ?? "").lowercased()
            let dressLike = label.contains("dress") || label.contains("cloth")
                || label.contains("outfit") || label.contains("body")
                || label.isEmpty
            guard dressLike, !label.contains("head") else { return }
            for material in materials {
                let key = ObjectIdentifier(material)
                if self.originalDressContents[key] == nil {
                    self.originalDressContents[key] = material.diffuse.contents
                }
                if preset == .classicCream {
                    material.diffuse.contents = self.originalDressContents[key]
                    continue
                }
                if let file = preset.textureFile,
                   let root = GardenAssetLoader.resourceRoot(),
                   let url = GardenAssetPaths.resolveTexture(file, root: root),
                   let image = NSImage(contentsOf: url) {
                    material.diffuse.contents = image
                } else {
                    let rgb = preset.fallbackRGB
                    material.diffuse.contents = NSColor(
                        calibratedRed: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1)
                }
            }
        }
    }

    private func containsVera(_ node: SCNNode) -> Bool {
        var current: SCNNode? = node
        while let item = current {
            if item === veraRoot || item.name == "Vera" || item.name == "Mia" { return true }
            current = item.parent
        }
        return false
    }
}

enum GardenClickTarget {
    case none, vera, cat
}
