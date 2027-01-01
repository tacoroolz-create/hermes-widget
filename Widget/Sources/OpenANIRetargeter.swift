import AVFoundation
import Foundation
import RealityKit
import simd

// MARK: - World-Space Retargeter (port of Uvi retarget.ts for RealityKit USDZ rigs)

final class OpenANISkeletonRig {
    private static let degToRad: Float = Float.pi / 180.0
    private static let up = SIMD3<Float>(0, 1, 0)
    private static let front = SIMD3<Float>(0, 0, 1)

    /// OpenANI-1 61-bone parent table (matching body.json / Uvi retarget.ts).
    static let openaniParents: [Int] = [
        -1, 0, 1, 2, 3, 4, 5, 6, 7, 5, 9, 10, 11, 12, 13, 14, 12, 16, 17, 12, 19, 20, 21, 12, 23, 24, 25,
        12, 27, 28, 29, 5, 31, 32, 33, 34, 35, 36, 34, 38, 39, 34, 41, 42, 43, 34, 45, 46, 47, 34, 49, 50,
        51, 0, 53, 54, 55, 0, 57, 58, 59,
    ]

    final class ArmCalibration {
        let sign: Float
        let clearance: Float
        let elevation: Float
        let scale: Float
        var swing = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

        init(sign: Float, clearance: Float, elevation: Float, scale: Float) {
            self.sign = sign
            self.clearance = clearance
            self.elevation = elevation
            self.scale = scale
        }
    }

    struct Binding {
        let jointIndex: Int
        let parentJointIndex: Int
        let parentBindingIndex: Int?
        let bone: Int
        let isLowerBody: Bool
        let align: simd_quatf
        let arm: ArmCalibration?
    }

    let jointCount: Int
    let parentIndices: [Int]
    let restLocal: [Transform]
    let restWorldRot: [simd_quatf]
    let restWorldPos: [SIMD3<Float>]
    let bindings: [Binding]
    let hipsJointIndex: Int?
    let restHipsY: Float

    init?(model: ModelEntity) {
        let names = model.jointNames
        let transforms = model.jointTransforms
        guard !names.isEmpty, names.count == transforms.count else { return nil }

        self.jointCount = names.count
        self.restLocal = transforms

        // Build path -> index map and parent indices from USDZ joint path hierarchy.
        var pathToIndex: [String: Int] = [:]
        var leafToIndex: [String: Int] = [:]
        for (idx, path) in names.enumerated() {
            pathToIndex[path] = idx
            let leaf = path.split(separator: "/").last.map(String.init) ?? path
            if leafToIndex[leaf] == nil {
                leafToIndex[leaf] = idx
            }
        }

        var parents = [Int](repeating: -1, count: names.count)
        for (idx, path) in names.enumerated() {
            if let slash = path.lastIndex(of: "/") {
                let parentPath = String(path[..<slash])
                parents[idx] = pathToIndex[parentPath] ?? -1
            }
        }
        self.parentIndices = parents

        // Compute rest world rotations & positions (respecting non-identity USDZ rest rotations).
        var worldRot = [simd_quatf](repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: names.count)
        var worldPos = [SIMD3<Float>](repeating: .zero, count: names.count)
        for i in 0..<names.count {
            let p = parents[i]
            if p >= 0 && p < i {
                worldRot[i] = simd_normalize(worldRot[p] * transforms[i].rotation)
                worldPos[i] = worldPos[p] + worldRot[p].act(transforms[i].translation)
            } else {
                worldRot[i] = simd_normalize(transforms[i].rotation)
                worldPos[i] = transforms[i].translation
            }
        }
        self.restWorldRot = worldRot
        self.restWorldPos = worldPos

        func jointIndex(_ leaf: String) -> Int? { leafToIndex[leaf] }

        let hipsIdx = jointIndex("J_Bip_C_Hips")
        self.hipsJointIndex = hipsIdx
        self.restHipsY = hipsIdx.map { worldPos[$0].y } ?? 0.90

        // Compute body span for Uvi arm clearance calibration.
        let leftFootY = jointIndex("J_Bip_L_Foot").map { worldPos[$0].y } ?? Float.infinity
        let rightFootY = jointIndex("J_Bip_R_Foot").map { worldPos[$0].y } ?? Float.infinity
        let bottomY = min(leftFootY, rightFootY)
        let neckY = (jointIndex("J_Bip_C_Neck") ?? jointIndex("J_Bip_C_Head")).map { worldPos[$0].y } ?? 1.4
        let span: Float = bottomY.isFinite ? max(0.8, neckY - bottomY) : 1.35

        var built: [Binding] = []

        func add(_ leaf: String, bone: Int, isLowerBody: Bool, align: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), arm: ArmCalibration? = nil) {
            guard let jIdx = jointIndex(leaf) else { return }
            var pBind: Int? = nil
            var cursor = parents[jIdx]
            while cursor >= 0 && pBind == nil {
                if let found = built.firstIndex(where: { $0.jointIndex == cursor }) {
                    pBind = found
                }
                cursor = parents[cursor]
            }
            built.append(Binding(
                jointIndex: jIdx,
                parentJointIndex: parents[jIdx],
                parentBindingIndex: pBind,
                bone: bone,
                isLowerBody: isLowerBody,
                align: align,
                arm: arm
            ))
        }

        // Pelvis & torso (folds OpenANI unmapped spine 2, 4 & neck 7 automatically in world space).
        add("J_Bip_C_Hips", bone: 0, isLowerBody: true)
        let hasSplitChest = jointIndex("J_Bip_C_UpperChest") != nil && jointIndex("J_Bip_C_Chest") != nil
        add("J_Bip_C_Spine", bone: hasSplitChest ? 1 : 2, isLowerBody: false)
        add("J_Bip_C_Chest", bone: hasSplitChest ? 3 : 5, isLowerBody: false)
        add("J_Bip_C_UpperChest", bone: 5, isLowerBody: false)
        add("J_Bip_C_Neck", bone: 6, isLowerBody: false)
        add("J_Bip_C_Head", bone: 8, isLowerBody: false)

        // Arms & fingers (folds OpenANI finger metacarpals 19, 23, 27, 41, 45, 49 automatically).
        func addArm(prefix: String, startBone: Int, sign: Float) {
            guard let uaIdx = jointIndex("\(prefix)_UpperArm"),
                  let laIdx = jointIndex("\(prefix)_LowerArm"),
                  let hIdx = jointIndex("\(prefix)_Hand") else { return }
            let a = worldPos[uaIdx]
            let b = worldPos[laIdx]
            let h = worldPos[hIdx]
            guard simd_distance(a, b) > 1e-5, simd_distance(b, h) > 1e-5 else { return }

            let shIdx = jointIndex("\(prefix)_Shoulder")
            let clavicle = shIdx.map { a - worldPos[$0] } ?? .zero
            let clavLen = simd_length(clavicle)
            let hipsX = hipsIdx.map { worldPos[$0].x } ?? 0
            let clearance = Self.clamp((0.118 - abs(a.x - hipsX) / span) * 3.8, 2 * Self.degToRad, 8.5 * Self.degToRad)
            let elevation: Float = clavLen > 1e-4 ? asinf(Self.clamp(clavicle.y / clavLen, -1, 1)) : 0
            let scale = min(Float(1.0), 0.085 / max(clavLen, 0.04))
            let armCal = ArmCalibration(sign: sign, clearance: clearance, elevation: elevation, scale: scale)

            let axis = SIMD3<Float>(sign, 0, 0)
            let upper = Self.straighten(b - a, target: axis, minDeg: 4)
            let fore = upper.act(h - b)
            var lower = Self.straighten(fore, target: axis, minDeg: 4) * upper

            if let idx1 = jointIndex("\(prefix)_Index1"), let lit1 = jointIndex("\(prefix)_Little1") {
                var roll = lower.act(worldPos[idx1] - worldPos[lit1])
                roll.x = 0
                if simd_length(roll) > 0.001 {
                    lower = Self.straighten(roll, target: Self.front, minDeg: 1.5, maxDeg: 30) * lower
                }
            }

            add("\(prefix)_Shoulder", bone: startBone, isLowerBody: false, arm: clavLen > 1e-4 ? armCal : nil)
            add("\(prefix)_UpperArm", bone: startBone + 1, isLowerBody: false, align: upper, arm: armCal)
            add("\(prefix)_LowerArm", bone: startBone + 2, isLowerBody: false, align: lower, arm: armCal)
            add("\(prefix)_Hand", bone: startBone + 3, isLowerBody: false, align: lower, arm: armCal)

            var thumbAlign = lower
            if let t1 = jointIndex("\(prefix)_Thumb1"), let t2 = jointIndex("\(prefix)_Thumb2") {
                let td = lower.act(worldPos[t2] - worldPos[t1])
                thumbAlign = Self.straighten(td, target: axis, minDeg: 8) * lower
            }
            add("\(prefix)_Thumb1", bone: startBone + 4, isLowerBody: false, align: thumbAlign, arm: armCal)
            add("\(prefix)_Thumb2", bone: startBone + 5, isLowerBody: false, align: thumbAlign, arm: armCal)
            add("\(prefix)_Thumb3", bone: startBone + 6, isLowerBody: false, align: thumbAlign, arm: armCal)

            var first = startBone + 7
            for finger in ["Index", "Middle", "Ring", "Little"] {
                add("\(prefix)_\(finger)1", bone: first, isLowerBody: false, align: lower, arm: armCal)
                add("\(prefix)_\(finger)2", bone: first + 1, isLowerBody: false, align: lower, arm: armCal)
                add("\(prefix)_\(finger)3", bone: first + 2, isLowerBody: false, align: lower, arm: armCal)
                first += 4
            }
        }

        addArm(prefix: "J_Bip_L", startBone: 9, sign: 1)
        addArm(prefix: "J_Bip_R", startBone: 31, sign: -1)

        // Legs (standing full-body mode only; untouched when seated).
        add("J_Bip_L_UpperLeg", bone: 53, isLowerBody: true)
        add("J_Bip_L_LowerLeg", bone: 54, isLowerBody: true)
        add("J_Bip_L_Foot", bone: 55, isLowerBody: true)
        add("J_Bip_L_ToeBase", bone: 56, isLowerBody: true)
        add("J_Bip_R_UpperLeg", bone: 57, isLowerBody: true)
        add("J_Bip_R_LowerLeg", bone: 58, isLowerBody: true)
        add("J_Bip_R_Foot", bone: 59, isLowerBody: true)
        add("J_Bip_R_ToeBase", bone: 60, isLowerBody: true)

        // Note: J_Sec_Hair* (Mia's 43 hair joints), J_Sec_*_Bust*, and J_Adj_*_FaceEye
        // are intentionally NOT added to bindings so hair/cloth/eye physics stay intact.
        self.bindings = built
    }

    /// Applies an OpenANI-1 pose frame onto transforms, smoothly blended from basePose.
    func apply(
        frame: OpenANIPoseFrame,
        onto transforms: inout [Transform],
        basePose: [Transform],
        seated: Bool,
        blend: Float
    ) {
        guard transforms.count == jointCount, basePose.count == jointCount,
              frame.rotations.count == 61 else { return }

        let alpha = Self.smoothstep(blend)
        guard alpha > 0.0001 else { return }

        // 1. Accumulate all 61 OpenANI bone rotations into world space.
        var openaniWorld = [simd_quatf](repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: 61)
        for i in 0..<61 {
            let p = Self.openaniParents[i]
            let local = simd_normalize(frame.rotations[i])
            openaniWorld[i] = p >= 0 ? simd_normalize(openaniWorld[p] * local) : local
        }

        // Remove OpenANI pelvis yaw heading when seated so upper-body gestures face forward
        // relative to the character's seated hips.
        let openaniFwd = openaniWorld[0].act(Self.front)
        let headingInv = simd_quatf(angle: -atan2f(openaniFwd.x, openaniFwd.z), axis: Self.up)

        // Compute basePose world rotations for accurate parent frames (essential for seated hips).
        var actualWorld = [simd_quatf](repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: jointCount)
        for i in 0..<jointCount {
            let p = parentIndices[i]
            let rot = simd_normalize(basePose[i].rotation)
            actualWorld[i] = (p >= 0 && p < i) ? simd_normalize(actualWorld[p] * rot) : rot
        }

        // Seated reference heading from the character's seated hips.
        var seatedHipsHeading = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        if seated, let hIdx = hipsJointIndex {
            let seatedDelta = actualWorld[hIdx] * restWorldRot[hIdx].inverse
            let f = seatedDelta.act(Self.front)
            seatedHipsHeading = simd_quatf(angle: atan2f(f.x, f.z), axis: Self.up)
        }

        // Track OpenANI delta world per binding for clavicle damping.
        var bindingDeltaWorld = [simd_quatf](repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: bindings.count)

        for (bIdx, binding) in bindings.enumerated() {
            if seated && binding.isLowerBody {
                // Keep hips and legs strictly in their seated chair/lounge pose.
                transforms[binding.jointIndex] = basePose[binding.jointIndex]
                continue
            }

            var deltaWorld: simd_quatf
            if seated {
                deltaWorld = simd_normalize(seatedHipsHeading * headingInv * openaniWorld[binding.bone])
            } else {
                deltaWorld = openaniWorld[binding.bone]
            }

            // Uvi clavicle damping & arm clearance swing.
            if let arm = binding.arm {
                if (binding.bone == 9 || binding.bone == 31), let pBind = binding.parentBindingIndex {
                    let parentDelta = bindingDeltaWorld[pBind]
                    var v = Self.logRotation(parentDelta.inverse * deltaWorld)
                    let z = arm.sign * v.z
                    if z >= 0 {
                        v.z = arm.sign * (z * arm.scale)
                    } else if arm.elevation <= Self.degToRad {
                        v.z = arm.sign * max(z * 0.15, -1.5 * Self.degToRad)
                    } else {
                        v.z = arm.sign * max(z * arm.scale, -min(arm.elevation * 0.65, 10 * Self.degToRad))
                    }
                    v.x *= 0.35 * arm.scale
                    v.y *= arm.scale
                    deltaWorld = simd_normalize(parentDelta * Self.expRotation(v))
                } else {
                    if binding.bone == 10 || binding.bone == 32 {
                        let dir = deltaWorld.act(SIMD3<Float>(arm.sign, 0, 0))
                        let hang = Self.smoothstep(
                            Self.clamp((-dir.y - 0.76) / 0.2, 0, 1)
                            * Self.clamp((arm.sign * dir.x + 0.05) / 0.2, 0, 1)
                        )
                        arm.swing = simd_quatf(angle: arm.sign * arm.clearance * hang, axis: Self.front)
                    }
                    deltaWorld = simd_normalize(arm.swing * deltaWorld)
                }
            }

            deltaWorld = simd_normalize(deltaWorld * binding.align)
            bindingDeltaWorld[bIdx] = deltaWorld

            // Convert world-space delta into the USDZ joint's local space (respecting non-identity rest).
            let targetWorld = simd_normalize(deltaWorld * restWorldRot[binding.jointIndex])
            let pIdx = binding.parentJointIndex
            let parentWorld = pIdx >= 0 ? actualWorld[pIdx] : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            let targetLocal = simd_normalize(parentWorld.inverse * targetWorld)

            let blendedLocal = simd_slerp(simd_normalize(basePose[binding.jointIndex].rotation), targetLocal, alpha)
            transforms[binding.jointIndex].rotation = simd_normalize(blendedLocal)
            actualWorld[binding.jointIndex] = simd_normalize(parentWorld * transforms[binding.jointIndex].rotation)

            // Subtle vertical pelvis bob when standing (clamped so feet stay planted).
            if !seated && binding.bone == 0 {
                let dy = Self.clamp(frame.rootPosition.y - restHipsY, -0.10, 0.10)
                var pos = basePose[binding.jointIndex].translation
                pos.y += dy * alpha * 0.5
                transforms[binding.jointIndex].translation = pos
            }
        }
    }

    // MARK: - Math Helpers

    private static func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
        min(hi, max(lo, v))
    }

    private static func smoothstep(_ t: Float) -> Float {
        let x = clamp(t, 0, 1)
        return x * x * (3 - 2 * x)
    }

    private static func straighten(_ dir: SIMD3<Float>, target: SIMD3<Float>, minDeg: Float, maxDeg: Float = 180) -> simd_quatf {
        let len = simd_length(dir)
        guard len > 1e-6 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        let q = simd_quatf(from: dir / len, to: target)
        let angleDeg = q.angle / degToRad
        return (angleDeg > minDeg && angleDeg <= maxDeg) ? q : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    }

    private static func logRotation(_ qIn: simd_quatf) -> SIMD3<Float> {
        let q = simd_normalize(qIn)
        let v = q.imag
        let n = simd_length(v)
        guard n > 1e-7 else { return .zero }
        let sign: Float = q.real < 0 ? -2.0 : 2.0
        return v * ((sign * atan2f(n, abs(q.real))) / n)
    }

    private static func expRotation(_ v: SIMD3<Float>) -> simd_quatf {
        let a = simd_length(v)
        let k: Float = a > 1e-7 ? sinf(a * 0.5) / a : 0.5
        return simd_normalize(simd_quatf(ix: v.x * k, iy: v.y * k, iz: v.z * k, r: cosf(a * 0.5)))
    }
}

// MARK: - Main-Actor Gesture Playback Controller

@MainActor
final class OpenANIGestureController {
    private static let fps: Double = 30.0
    private static let blendInSeconds: Double = 0.35
    private static let blendOutSeconds: Double = 0.40
    private static let maxStandingLeashMeters: Float = 0.45

    private let inferenceQueue = DispatchQueue(label: "veracity.openani.coreml", qos: .userInitiated)
    private let melLock = NSLock()
    nonisolated(unsafe) private var sharedMelConditioner: OpenANIMelConditioner?
    private var runtime: OpenANICoreMLRuntime?
    private var loadingStarted = false
    private var generatingWindow = false

    private weak var modelEntity: ModelEntity?
    private weak var characterRoot: Entity?
    private var rig: OpenANISkeletonRig?

    static let talkingGesturesKey = "veraCity.voice.talkingGestures"
    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.talkingGesturesKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.talkingGesturesKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.talkingGesturesKey)
        }
    }
    private var speaking = false
    private var blend: Float = 0
    private var overrideActive = false
    private var basePose: [Transform] = []

    private var frameQueue: [OpenANIPoseFrame] = []
    private var prevFrame: OpenANIPoseFrame?
    private var currFrame: OpenANIPoseFrame?
    private var framePhase: Double = 0

    var isOverridingPose: Bool { overrideActive && blend > 0.001 }

    init() {
        startAsyncModelLoad()
    }

    private func startAsyncModelLoad() {
        guard !loadingStarted else { return }
        loadingStarted = true
        inferenceQueue.async { [weak self] in
            guard let dir = OpenANICoreMLRuntime.locateResourceDirectory() else { return }
            do {
                let loaded = try OpenANICoreMLRuntime(directory: dir)
                if let self {
                    self.melLock.lock()
                    self.sharedMelConditioner = loaded.melConditioner
                    self.melLock.unlock()
                }
                DispatchQueue.main.async {
                    self?.runtime = loaded
                }
            } catch {
                // Non-fatal: app continues with standard USDZ animations if models are absent.
            }
        }
    }

    /// Attaches to the character's freshly loaded ModelEntity BEFORE playAnimation starts,
    /// so bind-pose non-identity rest rotations are captured accurately.
    func attach(modelEntity: ModelEntity?, characterRoot: Entity) {
        self.modelEntity = modelEntity
        self.characterRoot = characterRoot
        self.rig = modelEntity.flatMap { OpenANISkeletonRig(model: $0) }
        self.basePose = modelEntity?.jointTransforms ?? []
        self.blend = 0
        self.overrideActive = false
        self.frameQueue.removeAll()
        self.prevFrame = nil
        self.currFrame = nil
        self.framePhase = 0
    }

    func setSpeaking(_ on: Bool) {
        guard speaking != on else { return }
        speaking = on
        if on {
            requestNextWindowIfNeeded()
        }
    }

    nonisolated func feedSpeechPCM(_ buffer: AVAudioPCMBuffer) {
        melLock.lock()
        let cond = sharedMelConditioner
        melLock.unlock()
        cond?.append(buffer: buffer)
    }

    func noteClipChanged() {
        if overrideActive {
            blend = 0
            overrideActive = false
        }
        basePose = modelEntity?.jointTransforms ?? []
    }

    /// Called every RealityKit render frame (~60 fps) from SceneEvents.Update.
    func tick(
        deltaTime: Double,
        isSeated: Bool,
        canGesture: Bool,
        plantedPosition: SIMD3<Float>,
        yaw: Double,
        pausePlayback: () -> Void,
        resumePlayback: () -> Void
    ) {
        guard let model = modelEntity, let rig else { return }
        let dt = min(max(deltaTime, 0.0), 0.1)
        let wantsGesture = isEnabled && speaking && canGesture && runtime != nil

        if wantsGesture {
            requestNextWindowIfNeeded()
        }

        // Advance 30 fps OpenANI frame queue smoothly.
        if currFrame == nil, !frameQueue.isEmpty {
            currFrame = frameQueue.removeFirst()
            prevFrame = currFrame
            framePhase = 0
        }
        if currFrame != nil {
            framePhase += dt * Self.fps
            while framePhase >= 1.0, !frameQueue.isEmpty {
                prevFrame = currFrame
                currFrame = frameQueue.removeFirst()
                framePhase -= 1.0
            }
            if framePhase > 1.0 { framePhase = 1.0 }
        }

        let hasFrame = currFrame != nil
        if wantsGesture && hasFrame {
            if !overrideActive {
                basePose = model.jointTransforms
                pausePlayback()
                overrideActive = true
            }
            blend = min(1.0, blend + Float(dt / Self.blendInSeconds))
        } else if overrideActive {
            blend = max(0.0, blend - Float(dt / Self.blendOutSeconds))
            if blend <= 0.001 {
                blend = 0
                if basePose.count == model.jointTransforms.count {
                    model.jointTransforms = basePose
                }
                if !isSeated {
                    characterRoot?.position = plantedPosition
                }
                overrideActive = false
                frameQueue.removeAll()
                prevFrame = nil
                currFrame = nil
                if let rt = runtime {
                    inferenceQueue.async { rt.resetHistory() }
                }
                resumePlayback()
                return
            }
        } else {
            return
        }

        guard let curr = currFrame else { return }
        let prev = prevFrame ?? curr
        let t = Float(min(max(framePhase, 0.0), 1.0))
        let interpolated = Self.interpolate(from: prev, to: curr, t: t)

        var transforms = model.jointTransforms
        rig.apply(frame: interpolated, onto: &transforms, basePose: basePose, seated: isSeated, blend: blend)
        model.jointTransforms = transforms

        // Standing full-body tethered root motion around plantedPosition.
        if !isSeated, let root = characterRoot {
            let smooth = blend * blend * (3 - 2 * blend)
            var rx = interpolated.rootPosition.x
            var rz = interpolated.rootPosition.z
            let dist = hypotf(rx, rz)
            if dist > Self.maxStandingLeashMeters {
                let s = Self.maxStandingLeashMeters / dist
                rx *= s
                rz *= s
            }
            let c = Float(cos(yaw))
            let s = Float(sin(yaw))
            let worldDX = (rx * c + rz * s) * smooth
            let worldDZ = (-rx * s + rz * c) * smooth
            root.position = SIMD3<Float>(plantedPosition.x + worldDX, plantedPosition.y, plantedPosition.z + worldDZ)
        }
    }

    private func requestNextWindowIfNeeded() {
        guard speaking, !generatingWindow, frameQueue.count < 8, let rt = runtime else { return }
        generatingWindow = true
        let isSpeakingNow = speaking
        inferenceQueue.async { [weak self] in
            let generated = try? rt.generateWindow(speaking: isSpeakingNow)
            DispatchQueue.main.async {
                guard let self else { return }
                self.generatingWindow = false
                if let frames = generated, self.speaking {
                    self.frameQueue.append(contentsOf: frames)
                    if self.frameQueue.count < 8 {
                        self.requestNextWindowIfNeeded()
                    }
                }
            }
        }
    }

    private static func interpolate(from a: OpenANIPoseFrame, to b: OpenANIPoseFrame, t: Float) -> OpenANIPoseFrame {
        let pos = a.rootPosition + (b.rootPosition - a.rootPosition) * t
        var rots = [simd_quatf](repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: 61)
        for i in 0..<61 {
            rots[i] = simd_slerp(a.rotations[i], b.rotations[i], t)
        }
        return OpenANIPoseFrame(rootPosition: pos, rotations: rots)
    }
}
