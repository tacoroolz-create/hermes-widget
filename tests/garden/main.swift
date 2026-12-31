// Garden layout, waypoint routing, state machine, and 24-hour lighting.
// Foundation only — no AppKit, no SceneKit.
//
//   swiftc -o build/garden_test tests/garden/main.swift \
//       Widget/Sources/GardenMath.swift Widget/Sources/GardenLayout.swift \
//       Widget/Sources/GardenPath.swift Widget/Sources/GardenLighting.swift \
//       Widget/Sources/GardenStateMachine.swift Widget/Sources/GardenAssetPaths.swift \
//       && build/garden_test
import Foundation

func fail(_ message: String) -> Never {
    fputs("garden test failed: \(message)\n", stderr)
    exit(1)
}

func expect(_ cond: Bool, _ message: String) {
    if !cond { fail(message) }
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
guard let layoutURL = GardenAssetPaths.layoutURL(bundleResource: nil, cwd: cwd) else {
    fail("garden_layout.json not found under assets/vera-city/")
}
let layout: GardenLayout
do {
    layout = try GardenLayout.load(from: layoutURL)
} catch {
    fail("parse: \(error)")
}

let issues = layout.validate()
expect(issues.isEmpty, "layout issues: \(issues.joined(separator: "; "))")
expect(layout.props.count >= 10, "expected stage + 8 props (two chairs), got \(layout.props.count)")
expect(layout.anchors["trellis_lantern"] != nil, "trellis_lantern anchor decoded")
expect(abs(layout.anchors["trellis_lantern"]!.position.y - 2.64) < 0.001, "trellis lantern y")
expect(abs(layout.anchors["trellis_lantern"]!.position.z + 3.75) < 0.001, "trellis lantern z")
expect(abs((layout.anchors["trellis_lantern"]!.bulbOffset?.y ?? 0) + 0.30) < 0.001, "bulb offset y")
let bulb = GardenLantern.bulbWorld(in: layout)
expect(abs(bulb.x - 0.0) < 0.001 && abs(bulb.y - 2.34) < 0.001 && abs(bulb.z + 3.75) < 0.001,
       "lantern bulb world position")
expect(!GardenLantern.isCenterStage(bulb), "night lantern is not a center-stage light")
expect(GardenLantern.isCenterStage(GardenVec3(x: 0, y: 0.4, z: 0)), "lawn origin counts as center stage")
expect(layout.lampposts.count == 3, "three garden lampposts decoded")
expect(layout.lampposts.map(\.id) == ["lamp_west", "lamp_east", "lamp_back"], "lamppost ids")
expect(abs(layout.lampposts[0].position.x + 3.2) < 0.001, "west lamppost x")
expect(abs(layout.lampposts[1].position.x - 3.2) < 0.001, "east lamppost x")
expect(abs(layout.lampposts[2].position.z + 2.6) < 0.001, "back lamppost z")
expect(abs(layout.lampposts[0].bulbOffset.y - 1.85) < 0.001, "lamppost bulb offset")
expect(GardenLayout.parseLampposts(nil).count == 3, "missing lampposts fall back to three posts")
expect(GardenLayout.parseLampposts([]).isEmpty, "an explicit empty lamppost list stays empty")
let lampBulbs = layout.lampposts.map {
    GardenVec3(x: $0.position.x + $0.bulbOffset.x,
               y: $0.position.y + $0.bulbOffset.y,
               z: $0.position.z + $0.bulbOffset.z)
}
let nightLights = [GardenLantern.bulbWorld(in: layout)] + lampBulbs
expect(nightLights.count == 4, "trellis lantern plus three lampposts")
expect(nightLights.allSatisfy { !GardenLantern.isCenterStage($0) }, "no center-stage night light")
expect(layout.prop(id: "chair_vera") != nil && layout.prop(id: "chair_guest") != nil, "two garden chairs")
expect(layout.anchors.count >= 5, "five anchors")
for id in GardenLayout.requiredAnchors {
    expect(layout.anchors[id] != nil, "anchor \(id)")
}
for id in GardenLayout.requiredWaypoints {
    expect(layout.waypoints[id] != nil, "waypoint \(id)")
}
expect(layout.edges.count >= 8, "waypoint edges")
expect(layout.camera.fovDegrees > 40 && layout.camera.fovDegrees < 60, "camera fov")
expect(abs(layout.anchors["chair_seat"]!.position.x + 2.75) < 0.001, "chair_seat x")
expect(abs(layout.anchors["teacup_rest"]!.position.y - 0.72) < 0.001, "teacup_rest y")
expect(abs(layout.veraHeightMeters - 1.7) < 0.001, "vera height")

let graph = GardenPath.adjacency(waypoints: Array(layout.waypoints.keys), edges: layout.edges)
for a in GardenPath.Station.allCases {
    for b in GardenPath.Station.allCases {
        let path = GardenPath.route(from: a, to: b, layout: layout)
        expect(!path.isEmpty, "no path \(a.rawValue) -> \(b.rawValue)")
        expect(path.first == a.waypoint, "path starts at \(a.waypoint)")
        expect(path.last == b.waypoint, "path ends at \(b.waypoint)")
        for i in 0..<(path.count - 1) {
            let here = path[i], next = path[i + 1]
            expect((graph[here] ?? []).contains(next), "missing edge \(here)-\(next)")
        }
    }
}
let chairToLounge = GardenPath.route(from: .chat, to: .focus, layout: layout)
expect(chairToLounge.contains("wp_chair") && chairToLounge.contains("wp_lounge"), "chair to lounge")
expect(GardenPath.shortest(from: "wp_flowers", to: "wp_lounge", graph: graph).first == "wp_flowers",
       "flowers path starts at flowers")

var machine = GardenStateMachine()
expect(machine.snapshot.activity == .roam, "starts roaming")
expect(machine.snapshot.teacupOnRest && !machine.snapshot.teacupAttached, "cup starts on the table")
expect(!machine.snapshot.radioGlow, "radio starts dark")

var cues = machine.apply(GardenIntent(chatting: true))
expect(cues.contains(.walk(to: "wp_chair")), "chat walks to the chair")
expect(machine.snapshot.activity == .chat, "chat activity")
cues = machine.noteArrived(at: "wp_chair")
expect(cues.contains(.attachTeacup), "chat picks up the cup")
expect(cues.contains(.occupy(anchor: "chair_seat")), "chat sits")
expect(machine.snapshot.teacupAttached && !machine.snapshot.teacupOnRest, "cup in hand")
expect(machine.snapshot.clip == "sit_chair_tea", "tea clip")
expect(machine.snapshot.hold == .teacup, "holding tea")

cues = machine.apply(GardenIntent(chatting: false))
expect(cues.contains(.releaseTeacup), "idle chat puts the cup back")
expect(machine.snapshot.teacupOnRest && !machine.snapshot.teacupAttached, "cup restored")
expect(machine.snapshot.activity == .roam, "returns to roam")

cues = machine.apply(GardenIntent(musicPlaying: true))
expect(cues.contains(.radioGlow(true)), "music lights the radio")
expect(cues.contains(.walk(to: "wp_radio")), "music walks to the radio")
expect(machine.snapshot.radioGlow, "glow state on")
cues = machine.noteArrived(at: "wp_radio")
expect(cues.contains(.play(clip: "turn_radio")), "turns the radio")
expect(cues.contains(.occupy(anchor: "radio_stand")), "stands at the radio")
cues = machine.noteClipFinished("turn_radio")
expect(machine.snapshot.activity == .roam, "roams after tuning")
expect(machine.snapshot.radioGlow, "glow stays while music plays")
cues = machine.apply(GardenIntent(musicPlaying: true))
expect(!cues.contains(.walk(to: "wp_radio")), "does not retune while still playing")
cues = machine.apply(GardenIntent(musicPlaying: false))
expect(cues.contains(.radioGlow(false)), "glow off when music stops")
expect(!machine.snapshot.radioGlow, "radio dark")

cues = machine.apply(GardenIntent(focusActive: true))
expect(cues.contains(.walk(to: "wp_lounge")), "focus walks to the lounge")
cues = machine.noteArrived(at: "wp_lounge")
expect(cues.contains(.pickBook) && cues.contains(.openBook), "picks up and opens the book")
expect(machine.snapshot.bookOpen && !machine.snapshot.bookOnRest, "book open in hand")
expect(machine.snapshot.clip == "sit_lounge_read", "reading clip")
cues = machine.apply(GardenIntent(focusActive: false, focusFinished: true))
expect(cues.contains(.closeBook) && cues.contains(.releaseBook), "puts the book back")
expect(cues.contains(.play(clip: "stretch")), "stretch after focus")
expect(machine.snapshot.activity == .stretch, "stretch activity")
expect(machine.snapshot.bookOnRest && !machine.snapshot.bookOpen, "book closed on the stool")
cues = machine.noteClipFinished("stretch")
expect(machine.snapshot.activity == .roam, "roam after stretch")

cues = machine.apply(GardenIntent(listening: true, musicPlaying: true))
expect(machine.snapshot.activity == .chat, "listening wins over a fresh radio visit")
expect(machine.snapshot.radioGlow, "radio can glow during chat")

for hour in 0..<24 {
    let sample = GardenLighting.sample(hour: hour, minute: 0)
    expect(sample.hour >= 0 && sample.hour < 24, "hour \(hour) in range")
    expect(sample.sunIntensity > 0 && sample.ambientIntensity > 0, "hour \(hour) lit")
    expect(sample.sunColor.r >= 0 && sample.sunColor.r <= 1.01, "hour \(hour) sun r")
    expect(sample.sky.b >= 0 && sample.sky.b <= 1.01, "hour \(hour) sky")
    let named = GardenLighting.period(hour: hour)
    expect(sample.period == named, "hour \(hour) period \(sample.period) != \(named)")
    switch named {
    case .morning: expect(hour >= 6 && hour < 10, "morning hours")
    case .day: expect(hour >= 10 && hour < 16, "day hours")
    case .sunset: expect(hour >= 16 && hour < 20, "sunset hours")
    case .night: expect(hour >= 20 || hour < 6, "night hours")
    case .auto: fail("period should never be auto")
    }
}
let noon = GardenLighting.sample(hour: 12, minute: 0)
let midnight = GardenLighting.sample(hour: 0, minute: 0)
let predawn = GardenLighting.sample(hour: 5, minute: 0)
expect(noon.sunIntensity > midnight.sunIntensity, "noon brighter than midnight")
expect(midnight.lantern && !noon.lantern, "lantern at night only")
expect(midnight.ambientIntensity <= 60, "night ambient stays low")
expect(abs(midnight.ambientIntensity - 40) < 0.001, "night ambient is 40")
expect(abs(midnight.sunIntensity - 50) < 0.001, "night moon is 50")
expect(midnight.lanternIntensity <= 200, "trellis lantern stays intimate")
expect(abs(midnight.lanternIntensity - 165) < 0.001, "trellis lantern intensity")
expect(midnight.lampIntensity <= 150, "lampposts stay dimmer than the trellis")
expect(abs(midnight.lampIntensity - 120) < 0.001, "lamppost night intensity")
expect(abs(midnight.lanternEmission - 0.45) < 0.001, "candle glass emission")
expect(midnight.environmentIntensity <= 0.05, "night environment does not wash the garden")
expect(midnight.exposureOffset < 0, "night exposure stays negative")
expect(abs(midnight.exposureOffset + 0.65) < 0.001, "night exposure offset")
expect(noon.exposureOffset == 0, "daylight exposure stays neutral")
expect(noon.lanternIntensity == 0, "lantern off at noon")
expect(noon.lampIntensity == 0, "lampposts off at noon")
expect(!GardenLighting.wantsExposureAdaptation, "camera auto-exposure stays off")
expect(GardenLighting.wantsHDR, "HDR tone mapping stays on")
expect(GardenLighting.lanternAttenuationEnd <= 5.0, "trellis falloff stays inside the yard")
expect(GardenLighting.lampAttenuationEnd <= 5.0, "lamppost falloff stays inside the yard")
expect(abs(GardenLighting.lanternAttenuationStart - 0.35) < 0.001, "lantern falloff starts close")
expect(abs(GardenLighting.attenuationFalloffExponent - 2.0) < 0.001, "quadratic lantern falloff")
expect(abs(midnight.bloomIntensity - 0.28) < 0.001 && abs(midnight.bloomThreshold - 0.72) < 0.001,
       "night bloom gives lantern glass a soft halo")
expect(GardenLighting.sample(hour: 8, minute: 0, mode: .morning).period == .morning, "override morning")
expect(GardenLighting.sample(hour: 8, minute: 0, mode: .night).lantern, "override night lantern")
let dusk = GardenLighting.sample(hour: 19, minute: 30)
expect(dusk.lanternIntensity > noon.lanternIntensity, "lantern ramps at dusk")
expect(dusk.radioGlowAllowed, "radio glow allowed at dusk")
let blended = GardenLighting.sample(hour: 9, minute: 30)
expect(blended.sunIntensity > GardenLighting.sample(hour: 6, minute: 0).sunIntensity, "morning warms toward noon")
expect(GardenLighting.Mode.auto.menuTitle.contains("Real-Time"), "auto menu title")
let evenNight = GardenLighting.sample(hour: 5, minute: 0, evenLight: true)
expect(evenNight.ambientIntensity > predawn.ambientIntensity, "even light brighter than 5 AM")
expect(evenNight.sunIntensity >= 700 && evenNight.sunIntensity <= 820, "even light is gentle studio")
expect(evenNight.ambientIntensity < 600, "even light does not blow out fill")
expect(!evenNight.lantern, "even light is daylight")
expect(GardenLighting.sample(hour: 22, minute: 0, mode: .night, evenLight: true).period == .day,
       "even light overrides the night preset")
expect(GardenLighting.sample(hour: 22, minute: 0, mode: .night, evenLight: false).period == .night,
       "even light off restores the preset")
expect(GardenFireflies.count == 20, "twenty fireflies")
expect(GardenFireflies.specs.count == 20, "twenty firefly specs")
for spec in GardenFireflies.specs {
    expect(spec.position.x >= -3.6 && spec.position.x <= 3.6, "firefly x in garden")
    expect(spec.position.y >= 0.35 && spec.position.y <= 1.95, "firefly y in garden")
    expect(spec.position.z >= -3.4 && spec.position.z <= 3.2, "firefly z in garden")
    expect(spec.drift >= 0.25 && spec.drift <= 0.55, "firefly drift distance")
    expect(spec.driftDuration >= 4 && spec.driftDuration <= 8, "firefly drift duration")
    expect(spec.darkPause >= 1.5 && spec.darkPause <= 4.5, "firefly dark pause")
    expect(spec.fadeIn >= 0.5 && spec.fadeIn <= 0.9, "firefly fade in")
    expect(spec.hold >= 0.3 && spec.hold <= 0.7, "firefly hold")
    expect(spec.fadeOut >= 0.7 && spec.fadeOut <= 1.2, "firefly fade out")
}
expect(GardenFireflies.isVisible(sample: midnight, evenLight: false), "fireflies visible at night")
expect(!GardenFireflies.isVisible(sample: noon, evenLight: false), "fireflies hidden at noon")
expect(!GardenFireflies.isVisible(sample: evenNight, evenLight: true), "fireflies hidden under even light")
expect(GardenFireflies.opacity(sample: dusk, evenLight: false) > 0, "fireflies fade in at dusk")
expect(GardenFireflies.opacity(sample: noon, evenLight: false) == 0, "noon firefly opacity is zero")

expect(GardenDayLife.rootName == "daytimeLifeRoot", "daytime life root name")
expect(GardenDayLife.butterfliesRootName == "butterfliesRoot", "butterflies root name")
expect(GardenDayLife.dragonfliesRootName == "dragonfliesRoot", "dragonflies root name")
expect(GardenDayLife.breezeRootName == "breezeRoot", "breeze root name")
expect(GardenDayLife.butterflyCount >= 3 && GardenDayLife.butterflyCount <= 4, "three or four butterflies")
expect(GardenDayLife.butterflies.count == GardenDayLife.butterflyCount, "butterfly specs match count")
expect(GardenDayLife.dragonflyCount == 2 && GardenDayLife.dragonflies.count == 2, "two dragonflies")
expect(GardenDayLife.petalCount >= 5 && GardenDayLife.petals.count >= 5, "sparse breeze petals")
expect(GardenDayLife.ladybugCount == 2 && GardenDayLife.ladybugs.count == 2, "two quiet ladybugs")
for fly in GardenDayLife.butterflies {
    expect(fly.flapDuration >= 0.18 && fly.flapDuration <= 0.28, "butterfly flap tempo")
    expect(fly.pause >= 1.5 && fly.pause <= 3.5, "butterfly hover pause")
    expect(fly.path.allSatisfy { $0.y >= 0.45 && $0.y <= 1.65 }, "butterfly height over the garden")
}
for fly in GardenDayLife.dragonflies {
    expect(fly.hover >= 2.5 && fly.hover <= 5.0, "dragonfly hover")
    expect(fly.dart >= 0.6 && fly.dart <= 1.4, "dragonfly dart")
    expect(fly.path.allSatisfy { $0.y >= 0.85 && $0.y <= 2.10 }, "dragonfly height")
}
for petal in GardenDayLife.petals {
    expect(petal.size >= 0.025 && petal.size <= 0.035, "petal size")
    expect(petal.duration >= 9 && petal.duration <= 15, "petal drift duration")
}
expect(GardenDayLife.isVisible(sample: noon, evenLight: false), "daytime life visible at noon")
expect(!GardenFireflies.isVisible(sample: noon, evenLight: false), "fireflies stay hidden at noon")
expect(!GardenDayLife.isVisible(sample: midnight, evenLight: false), "daytime life hidden at night")
expect(GardenFireflies.isVisible(sample: midnight, evenLight: false), "fireflies visible at night")
expect(GardenDayLife.isVisible(sample: evenNight, evenLight: true), "even light shows daytime life")
expect(!GardenFireflies.isVisible(sample: evenNight, evenLight: true), "even light hides fireflies")
expect(GardenDayLife.opacity(sample: noon, evenLight: false) == 1, "noon daytime life is fully visible")
expect(GardenDayLife.opacity(sample: midnight, evenLight: false) == 0, "midnight daytime life is hidden")

expect(abs(GardenLocomotion.walkSpeedMetersPerSecond - 1.039) < 0.0001, "walk speed is 75% of CMU stride")
expect(abs(GardenLocomotion.playbackTempo - 0.75) < 0.0001, "calm playback tempo")
expect(abs(GardenLocomotion.sunriseTempo - 0.65) < 0.0001, "sunrise playback tempo")
expect(GardenRoutine.centerStayMin >= 120 && GardenRoutine.duration(for: .standCenter, cycle: 0) >= 120,
       "initial center stay is at least two minutes")
expect(GardenRoutine.idleClip(cycle: 0) == "sunrise", "first cycle opens with the sunrise salutation")
expect(GardenRoutine.next(after: .idleMove) == .standAfterIdle, "salutation is followed by a stand")
expect(GardenRoutine.duration(for: .standAfterIdle, cycle: 0) >= 55
        && GardenRoutine.duration(for: .standAfterIdle, cycle: 0) <= 75,
       "post-salutation stand is about one minute")
expect(GardenRoutine.duration(for: .sitTea, cycle: 0) >= 180, "tea chair stay is at least three minutes")
expect(GardenRoutine.next(after: .sitTea) == .standAfterTea, "standing pause between chairs")
expect(GardenRoutine.duration(for: .standAfterTea, cycle: 1) >= 90, "stand between chairs is at least 90s")
expect(GardenRoutine.duration(for: .sitLounge, cycle: 0) >= 180, "chaise lounge stay is at least three minutes")
expect(GardenRoutine.sequence == [
    .standCenter, .idleMove, .standAfterIdle, .walkTea, .sitTea,
    .standAfterTea, .walkLounge, .sitLounge, .walkCenter,
], "calm chair routine order")
expect(GardenRoutine.turnDuration >= 0.45 && GardenRoutine.turnDuration <= 0.75, "calm turn duration")
expect(GardenRoutine.crossfadeDuration >= 0.35 && GardenRoutine.crossfadeDuration <= 0.50, "calm crossfade")
var clock = GardenRoutineClock()
let first = clock.start(.standCenter)
expect(clock.pending, "routine starts with one pending step")
clock.cancel()
expect(!clock.pending, "user action cancels the pending step")
expect(!clock.finish(token: first), "cancelled timer cannot advance the routine")
let resumed = clock.resume(at: .sitTea)
expect(clock.pending && clock.step == .sitTea, "routine resumes with a single seated rest")
expect(clock.finish(token: resumed), "only the live token advances")
expect(clock.step == .standAfterTea, "tea sit advances to the standing pause")
expect(GardenRoutine.resumeStep(after: .chat, waypoint: "wp_chair") == .sitTea,
       "chat handback starts with a seated rest")
var teaMachine = GardenStateMachine()
_ = teaMachine.beginRoutineTeaSit()
let chatWhileSeated = teaMachine.apply(GardenIntent(chatting: true))
expect(!chatWhileSeated.contains(.walk(to: "wp_chair")), "chat does not restart a walk if already seated")
expect(teaMachine.snapshot.teacupAttached, "chat keeps the teacup if she is already seated")
expect(abs(GardenLocomotion.wallDuration(clipDuration: 5.0, speed: 0.75) - (5.0 / 0.75)) < 0.0001,
       "slowed clips wait duration/speed")
expect(GardenLocomotion.translatesRoot(clip: "walk"), "only walk translates the root")
expect(!GardenLocomotion.translatesRoot(clip: "idle"), "idle stays planted")
expect(!GardenLocomotion.translatesRoot(clip: "sit_chair_tea"), "sit stays planted")
expect(!GardenLocomotion.translatesRoot(clip: "turn_radio"), "radio stays planted")
expect(!GardenLocomotion.translatesRoot(clip: "sit_lounge_read"), "read stays planted")
expect(!GardenLocomotion.translatesRoot(clip: "stretch"), "stretch stays planted")
expect(!GardenLocomotion.translatesRoot(clip: "yoga"), "yoga stays planted")
expect(!GardenLocomotion.translatesRoot(clip: "laugh"), "laugh stays planted")
expect(GardenLocomotion.shouldCancelWalk(playing: "idle"), "idle cancels a leftover walk")
expect(!GardenLocomotion.shouldCancelWalk(playing: "walk"), "walk keeps translating")

expect(GardenEmotes.idleMovementIDs == ["yoga", "stretch_yawn", "look_around"], "three idle movements")
expect(GardenEmotes.spriteIdleIDs == ["chin_rub", "dress_straighten", "look_around", "nail_check", "stretch", "yawn"],
       "six sprite idle movements")
expect(GardenEmotes.clipFiles(for: "look_around").first == "vera_idle_look_around.usdz",
       "look around prefers the new idle clip")
expect(GardenEmotes.clipFiles(for: "stretch").contains("vera_stretch.usdz"),
       "stretch still falls back to the older clip")
expect(GardenEmotes.spriteIdleFidget(pick: 0, available: GardenEmotes.spriteIdleIDs, avoiding: "chin_rub") != "chin_rub",
       "standing fidgets do not repeat")
expect(GardenEmotes.spriteIdleDelay(pick: 0) >= 14 && GardenEmotes.spriteIdleDelay(pick: 0) <= 26,
       "standing fidgets wait 14 to 26 seconds")
expect(GardenEmotes.faceWeights(for: "yawn")["Fcl_MTH_O"] == 0.74, "yawn opens the mouth")
expect(GardenEmotes.faceWeights(for: "stretch")["Fcl_EYE_Close"] == 0.82, "stretch closes the eyes")
expect(GardenEmotes.emoteIDs == ["laugh", "shrug", "sad", "bow", "dance"], "five emotes including dance")
expect(GardenEmotes.duration(of: "yoga") == 2.42, "yoga duration")
expect(GardenEmotes.duration(of: "stretch_yawn") == 5.00, "stretch yawn duration")
expect(GardenEmotes.duration(of: "look_around") == 4.08, "look around duration")
expect(GardenEmotes.duration(of: "laugh") == 4.50, "laugh duration")
expect(GardenEmotes.duration(of: "shrug") == 1.17, "shrug duration")
expect(GardenEmotes.duration(of: "sad") == 5.00, "sad duration")
expect(GardenEmotes.duration(of: "bow") == 2.50, "bow duration")
expect(GardenEmotes.emote(forExpression: "happy") == "laugh", "happy laughs")
expect(GardenEmotes.emote(forExpression: "excited") == "laugh", "excited laughs")
expect(GardenEmotes.emote(forExpression: "thinking") == "shrug", "thinking shrugs")
expect(GardenEmotes.emote(forExpression: "confused") == "shrug", "confused shrugs")
expect(GardenEmotes.emote(forExpression: "surprised") == "shrug", "surprised shrugs")
expect(GardenEmotes.emote(forExpression: "sad") == "sad", "sad emote")
expect(GardenEmotes.emote(forExpression: "flustered") == "sad", "flustered is sad")
expect(GardenEmotes.emote(forExpression: "greeting") == "bow", "greeting bows")
expect(GardenEmotes.emote(forExpression: "neutral") == nil, "neutral has no emote")
let fidget0 = GardenEmotes.idleFidget(pick: 0, available: ["yoga", "stretch_yawn", "look_around", "stretch"])
let fidget1 = GardenEmotes.idleFidget(pick: 1, available: ["yoga", "stretch_yawn", "look_around"])
let fidget2 = GardenEmotes.idleFidget(pick: 2, available: ["yoga", "stretch_yawn", "look_around"])
expect(fidget0 != "yoga" && fidget1 != "yoga" && fidget2 != "yoga", "yoga is never scheduled solo")
expect([fidget0, fidget1, fidget2].contains("sunrise"), "sunrise salutation is an idle choice")
expect(GardenEmotes.sequence(for: "sunrise") == ["yoga", "stretch_yawn"], "sunrise chains yoga then stretch")
expect(GardenEmotes.sequence(for: "sunrise", available: ["yoga", "stretch_yawn"]) == ["yoga", "stretch_yawn"],
       "missing salutation keeps the two-clip fallback")
expect(GardenEmotes.sequence(for: "sunrise", available: ["sunrise_salutation", "yoga", "stretch_yawn"])
        == ["sunrise_salutation"], "seamless sunrise salutation is a single clip")
expect(GardenEmotes.idleFidget(pick: 0, available: ["sunrise_salutation", "look_around"]) != nil,
       "salutation alone can schedule sunrise")
expect(GardenEmotes.idleFidget(pick: 0, available: ["stretch"]) == "stretch", "stretch is the fallback fidget")
expect(!GardenEmotes.loops("yoga") && GardenEmotes.loops("idle"), "fidgets are one-shots")
expect(!GardenEmotes.loops("sunrise_salutation"), "sunrise salutation is a one-shot")
expect(abs(GardenEmotes.speed(of: "idle") - 0.75) < 0.0001, "idle plays at 75%")
expect(abs(GardenEmotes.speed(of: "laugh") - 0.75) < 0.0001, "emotes play at 75%")
expect(abs(GardenEmotes.speed(of: "yoga", sunrise: true) - 0.65) < 0.0001, "sunrise yoga is 65%")
expect(abs(GardenEmotes.duration(of: "sunrise_salutation") - 8.17) < 0.0001, "salutation clip duration")
expect(abs(GardenEmotes.speed(of: "sunrise_salutation") - 0.70) < 0.0001, "salutation plays at 70%")
expect(abs(GardenEmotes.wallDuration(of: "sunrise_salutation") - (8.17 / 0.70)) < 0.0001,
       "salutation wall time is about 11.5s")
expect(abs(GardenEmotes.wallDuration(of: "stretch_yawn") - (5.0 / 0.75)) < 0.0001, "stretch timer uses speed")
expect(!GardenLocomotion.translatesRoot(clip: "sunrise_salutation"), "salutation stays planted")

expect(GardenAssetPaths.sceneFiles.count == 12, "scene usdz names include lantern, lampposts, and cat")
expect(GardenAssetPaths.sceneFiles.contains("prop_trellis_lantern.usdz"), "lantern asset listed")
expect(GardenAssetPaths.sceneFiles.contains("prop_garden_lamppost.usdz"), "lamppost asset listed")
expect(GardenAssetPaths.sceneFiles.contains("prop_garden_cat.usdz"), "garden cat asset listed")
expect(GardenAssetPaths.animationFiles.count == 22, "twenty-two animation clips")
for name in ["vera_idle_chin_rub.usdz", "vera_idle_dress_straighten.usdz", "vera_idle_look_around.usdz",
             "vera_idle_nail_check.usdz", "vera_idle_stretch.usdz", "vera_idle_yawn.usdz"] {
    expect(GardenAssetPaths.animationFiles.contains(name), "lists \(name)")
}
for name in ["vera_emote_yoga.usdz", "vera_emote_stretch_yawn.usdz", "vera_emote_look_around.usdz",
             "vera_emote_laugh.usdz", "vera_emote_shrug.usdz", "vera_emote_sad.usdz", "vera_emote_bow.usdz",
             "vera_emote_sunrise_salutation.usdz", "vera_emote_dance.usdz", "vera_sit_chair_tea_sip.usdz"] {
    expect(GardenAssetPaths.animationFiles.contains(name), "lists \(name)")
}
expect(GardenAssetPaths.textureFiles.contains("vera_dress_sage.png"), "sage dress texture listed")
let roots = GardenAssetPaths.candidateRoots(bundleResource: URL(fileURLWithPath: "/Bundle/Resources"), cwd: cwd)
expect(roots.first?.lastPathComponent == "vera-city", "bundle root first")
expect(GardenAssetPaths.resolveUSDZ("usdz/missing.usdz", root: cwd) == nil, "missing usdz is nil")

print("garden tests passed")
