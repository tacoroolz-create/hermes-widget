import AppKit
import SceneKit

/// Assembles the tea garden, plays Vera's clips, and walks her along the
/// waypoint graph. All SceneKit mutation stays on the main actor.
final class GardenSceneController {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    let lighting = GardenLightingController()
    private(set) var layout: GardenLayout
    private var machine = GardenStateMachine()
    private let veraRoot = SCNNode()
    private var clipPlayers: [String: [SCNAnimationPlayer]] = [:]
    private var currentClip = "idle"
    private var propNodes: [String: SCNNode] = [:]
    private var teacupNode: SCNNode?
    private var bookNode: SCNNode?
    private var rightHand: SCNNode?
    private var walkTimer: Timer?
    private var roamTimer: Timer?
    private var clipFinishWork: DispatchWorkItem?
    private var walkPath: [GardenVec3] = []
    private var walkIndex = 0
    private var walkGoal: String?
    private var occupyAnchor: String?
    private var yaw: Double = 0
    private var roamPick = 0
    var onSnapshot: ((GardenSnapshot) -> Void)?

    var snapshot: GardenSnapshot { machine.snapshot }

    init() {
        layout = GardenAssetLoader.loadLayout() ?? GardenLayout(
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
            edges: [])
        assemble()
    }

    func apply(intent: GardenIntent) {
        let cues = machine.apply(intent)
        run(cues)
        lighting.setMusicPlaying(intent.musicPlaying)
        onSnapshot?(machine.snapshot)
        if machine.snapshot.activity == .roam {
            scheduleRoam()
        } else {
            roamTimer?.invalidate()
            roamTimer = nil
        }
    }

    func requestRoam() {
        apply(intent: GardenIntent(roamRequested: true))
        strollSomewhere()
    }

    // MARK: - Assembly

    private func assemble() {
        for prop in layout.props {
            let node = GardenAssetLoader.loadNode(asset: prop.asset) {
                GardenAssetLoader.placeholderProp(id: prop.id)
            }
            node.name = prop.id
            node.position = scn(prop.position)
            node.eulerAngles = SCNVector3(0, prop.rotationY, 0)
            node.scale = SCNVector3(prop.scale, prop.scale, prop.scale)
            scene.rootNode.addChildNode(node)
            propNodes[prop.id] = node
            if prop.id == "prop_teacup" { teacupNode = node }
            if prop.id == "prop_hinged_book" { bookNode = node }
        }
        if layout.props.isEmpty {
            let stage = GardenAssetLoader.placeholderProp(id: "garden_stage")
            scene.rootNode.addChildNode(stage)
        }

        loadVera()
        let radio = layout.prop(id: "prop_vintage_radio")?.position
            ?? GardenVec3(x: -1.77, y: 0.72, z: -0.47)
        lighting.attach(to: scene, radioPosition: radio)

        let cam = SCNCamera()
        cam.fieldOfView = CGFloat(layout.camera.fovDegrees)
        cam.zNear = 0.05
        cam.zFar = 80
        cameraNode.camera = cam
        cameraNode.position = scn(layout.camera.position)
        cameraNode.look(at: scn(layout.camera.lookAt))
        cameraNode.name = "GardenCamera"
        scene.rootNode.addChildNode(cameraNode)

        veraRoot.position = scn(layout.veraPosition)
        yaw = layout.veraRotationY
        veraRoot.eulerAngles = SCNVector3(0, yaw, 0)
        play(clip: "idle")
        scheduleRoam()
    }

    private func loadVera() {
        veraRoot.name = "Vera"
        let idleAsset = "usdz/animations/vera_idle.usdz"
        let idle = GardenAssetLoader.loadNode(asset: idleAsset) {
            GardenAssetLoader.placeholderVera()
        }
        for child in idle.childNodes { veraRoot.addChildNode(child) }
        if veraRoot.childNodes.isEmpty { veraRoot.addChildNode(idle) }
        scene.rootNode.addChildNode(veraRoot)

        attachPlayers(from: veraRoot, clip: "idle")
        let others: [(String, String)] = [
            ("walk", "vera_walk.usdz"),
            ("sit_chair_tea", "vera_sit_chair_tea.usdz"),
            ("turn_radio", "vera_turn_radio.usdz"),
            ("sit_lounge_read", "vera_sit_lounge_read.usdz"),
            ("stretch", "vera_stretch.usdz"),
        ]
        for (clip, file) in others {
            guard let root = GardenAssetLoader.resourceRoot(),
                  let url = GardenAssetPaths.resolveUSDZ(file, root: root),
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
        for (_, players) in clipPlayers {
            for player in players {
                player.animation.repeatCount = .greatestFiniteMagnitude
                player.animation.isRemovedOnCompletion = false
                player.animation.blendInDuration = 0.25
                player.animation.blendOutDuration = 0.25
                player.animation.usesSceneTimeBase = false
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
        walkPath = points
        walkIndex = 0
        walkGoal = waypoint
        play(clip: "walk")
        startWalkTimer()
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
        guard walkIndex < walkPath.count else {
            finishWalk()
            return
        }
        let target = walkPath[walkIndex]
        let here = GardenVec3(x: Double(veraRoot.position.x), y: 0, z: Double(veraRoot.position.z))
        let dist = here.distance(to: target)
        let speed = 1.15
        let step = speed / 30.0
        if dist <= step {
            veraRoot.position = SCNVector3(target.x, 0, target.z)
            walkIndex += 1
            if walkIndex >= walkPath.count { finishWalk() }
            return
        }
        let t = step / dist
        let next = here.lerp(to: target, t: t)
        let desiredYaw = here.yaw(toward: target)
        yaw = GardenMath.lerpAngle(from: yaw, to: desiredYaw, t: 0.25)
        veraRoot.position = SCNVector3(next.x, 0, next.z)
        veraRoot.eulerAngles = SCNVector3(0, yaw, 0)
    }

    private func finishWalk() {
        walkTimer?.invalidate()
        walkTimer = nil
        let goal = walkGoal ?? machine.snapshot.waypoint
        walkGoal = nil
        let cues = machine.noteArrived(at: goal)
        run(cues)
        onSnapshot?(machine.snapshot)
        if machine.snapshot.activity == .radio || machine.snapshot.activity == .stretch {
            scheduleClipFinish(machine.snapshot.clip, after: machine.snapshot.activity == .stretch ? 2.4 : 2.0)
        }
        if machine.snapshot.activity == .roam { scheduleRoam() }
    }

    private func occupy(_ anchorID: String) {
        occupyAnchor = anchorID
        guard let anchor = layout.anchors[anchorID] else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.35
        veraRoot.position = SCNVector3(anchor.position.x, 0, anchor.position.z)
        yaw = anchor.rotationY
        veraRoot.eulerAngles = SCNVector3(0, yaw, 0)
        SCNTransaction.commit()
    }

    private func play(clip: String) {
        currentClip = clip
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.25
        for (name, players) in clipPlayers {
            let on: CGFloat = name == clip ? 1 : 0
            for player in players { player.blendFactor = on }
        }
        SCNTransaction.commit()
        if clipPlayers[clip] == nil || clipPlayers[clip]?.isEmpty == true {
            // Placeholder Vera has no skeleton; keep her facing the action.
        }
    }

    private func scheduleClipFinish(_ clip: String, after delay: TimeInterval) {
        clipFinishWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let cues = self.machine.noteClipFinished(clip)
            self.run(cues)
            self.onSnapshot?(self.machine.snapshot)
            if self.machine.snapshot.activity == .roam { self.scheduleRoam() }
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
        guard let book = bookNode, let rest = layout.anchors["book_rest"] else { return }
        setBook(open: false)
        book.removeFromParentNode()
        book.position = scn(rest.position)
        book.eulerAngles = SCNVector3(0, rest.rotationY, 0)
        book.scale = SCNVector3(rest.scale, rest.scale, rest.scale)
        scene.rootNode.addChildNode(book)
    }

    private func setBook(open: Bool) {
        guard let book = bookNode else { return }
        let left = book.childNode(withName: "BookHalf_Left", recursively: true)
        let right = book.childNode(withName: "BookHalf_Right", recursively: true)
        let angle: CGFloat = open ? 1.15 : 0
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.45
        left?.eulerAngles = SCNVector3(0, 0, angle)
        right?.eulerAngles = SCNVector3(0, 0, -angle)
        SCNTransaction.commit()
    }

    // MARK: - Roam

    private func scheduleRoam() {
        guard machine.snapshot.activity == .roam, walkTimer == nil else { return }
        // The intent timer asks every half second. Restarting the wait each
        // time would keep her standing in one place forever.
        if roamTimer != nil { return }
        let delay = TimeInterval(10 + (roamPick % 16))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.strollSomewhere()
        }
        RunLoop.main.add(timer, forMode: .common)
        roamTimer = timer
    }

    private func strollSomewhere() {
        roamTimer = nil
        guard machine.snapshot.activity == .roam, walkTimer == nil else { return }
        roamPick += 1
        let target = machine.roamTarget(excluding: machine.snapshot.waypoint, pick: roamPick)
        machine.noteRoam(to: machine.snapshot.waypoint)
        walk(to: target)
    }

    private func scn(_ v: GardenVec3) -> SCNVector3 {
        SCNVector3(v.x, v.y, v.z)
    }
}
