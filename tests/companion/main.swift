// Vera City companion features: camera, time of day, lock menu, ambience,
// sway, tea sip, wardrobe, cat, and music panel. Foundation only.
//
//   swiftc -o build/companion_test tests/companion/main.swift \
//       Widget/Sources/GardenMath.swift Widget/Sources/GardenLayout.swift \
//       Widget/Sources/GardenPath.swift \
//       Widget/Sources/GardenLighting.swift Widget/Sources/GardenTimeOfDay.swift \
//       Widget/Sources/GardenCamera.swift Widget/Sources/GardenLock.swift \
//       Widget/Sources/GardenClickMenu.swift Widget/Sources/GardenAmbience.swift \
//       Widget/Sources/GardenSway.swift Widget/Sources/GardenTeaSip.swift \
//       Widget/Sources/GardenWardrobe.swift Widget/Sources/GardenCat.swift \
//       Widget/Sources/GardenMusicPanel.swift Widget/Sources/GardenLocomotion.swift \
//       Widget/Sources/GardenEmotes.swift Widget/Sources/GardenFireflies.swift \
//       Widget/Sources/GardenDayLife.swift Widget/Sources/GardenAssetPaths.swift \
//       && build/companion_test
import Foundation

func fail(_ message: String) -> Never {
    fputs("companion test failed: \(message)\n", stderr)
    exit(1)
}

func expect(_ cond: Bool, _ message: String) {
    if !cond { fail(message) }
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let camera = GardenLayout.Camera(
    position: GardenVec3(x: 4.6, y: 5.4, z: 9.2),
    lookAt: GardenVec3(x: -0.2, y: 0.55, z: -0.1),
    fovDegrees: 50.7)
let home = GardenCamera.pose(from: camera)
expect(home.distance > GardenCamera.minDistance && home.distance < GardenCamera.maxDistance,
       "default camera distance sits inside the clamp")
expect(abs(home.fovDegrees - 50.7) < 0.001, "default fov preserved")
let zoomedIn = GardenCamera.zoom(home, delta: -40)
expect(abs(zoomedIn.distance - GardenCamera.minDistance) < 0.0001, "zoom in clamps before clipping hedges")
let zoomedOut = GardenCamera.zoom(home, delta: 40)
expect(abs(zoomedOut.distance - GardenCamera.maxDistance) < 0.0001, "zoom out clamps to the garden vista")
expect(abs(GardenCamera.minDistance - 2.2) < 0.0001, "close-up zoom reaches 2.2 m")
expect(abs(GardenCamera.maxDistance - 13.5) < 0.0001, "wide vista reaches 13.5 m")
let stepped = GardenCamera.zoomIn(home)
expect(stepped.distance < home.distance, "plus zoom moves closer")
expect(GardenCamera.zoomOut(home).distance > home.distance, "minus zoom pulls back")
let orbited = GardenCamera.orbit(home, deltaX: 400, homeYaw: home.yaw)
let yawDelta = GardenMath.shortestAngle(from: home.yaw, to: orbited.yaw)
expect(yawDelta < 0, "dragging right orbits with the inverted horizontal sign")
expect(GardenCamera.invertHorizontalOrbit, "horizontal orbit inverted")
expect(!GardenCamera.invertVerticalOrbit, "vertical orbit sign flipped")
expect(!GardenCamera.invertScrollZoom, "scroll and pinch zoom sign flipped")
let spun = GardenCamera.orbit(home, deltaX: -500, homeYaw: home.yaw)
expect(abs(GardenMath.shortestAngle(from: home.yaw, to: spun.yaw)) > 1.0, "orbit can travel past the old scenic clamp")
let tilted = GardenCamera.orbit(home, deltaX: 0, deltaY: 800, homeYaw: home.yaw)
expect(tilted.pitch <= GardenCamera.maxPitch + 0.0001, "pitch stays at or below 68 degrees")
expect(GardenCamera.minPitch >= 8.0 * Double.pi / 180.0 - 0.0001, "pitch floor is about 8 degrees")
expect(GardenCamera.isClick(dx: 2, dy: 2), "small pointer travel is a click")
expect(!GardenCamera.isClick(dx: 12, dy: 0), "a drag is not a click")
let vera = GardenVec3(x: -0.95, y: 0, z: 1.55)
let close = GardenCamera.apply(preset: .closeOnVera, home: home, vera: vera)
expect(close.followVera && close.preset == .closeOnVera, "close on Vera follows her")
expect(close.distance <= GardenCamera.closeDistance + 0.001, "close preset is nearer than the vista")
let tea = GardenCamera.apply(preset: .teaCorner, home: home, vera: vera)
expect(abs(tea.lookAt.x - GardenCamera.teaLookAt.x) < 0.001, "tea corner frames the table")
let chaise = GardenCamera.apply(preset: .chaiseLounge, home: home, vera: vera)
expect(abs(chaise.lookAt.x - GardenCamera.chaiseLookAt.x) < 0.001, "chaise preset frames the lounge")
let followed = GardenCamera.follow(close, vera: GardenVec3(x: -2.75, y: 0, z: -0.3))
expect(abs(followed.lookAt.x + 2.75) < 0.001, "follow updates look-at to Vera")
let reset = home
expect(reset.preset == .fullGarden && !reset.followVera, "reset pose is the full garden")
let placed = GardenCamera.position(of: home)
expect(placed.distance(to: camera.position) < 0.05, "home pose reconstructs the layout camera")

var clock = GardenTimeOfDay()
expect(clock.liveClock, "live clock starts on")
expect(clock.label() == "Live", "live clock label")
clock.scrub(18.5)
expect(!clock.liveClock, "dragging the slider turns live clock off")
expect(abs(clock.sliderHour - 18.5) < 0.0001, "slider stores the scrubbed hour")
expect(clock.label().contains("Golden Hour") || clock.label().contains("Dusk"), "scrubbed label names the period")
expect(clock.clockText(hour: 18.5) == "6:30 PM", "golden hour clock text")
expect(clock.clockText(hour: 22) == "10:00 PM", "night clock text")
clock.scrub(-3)
expect(clock.sliderHour == 0, "slider clamps below zero")
clock.scrub(30)
expect(clock.sliderHour == 24, "slider clamps above 24")
clock.setLiveClock(true)
expect(clock.liveClock, "live clock can be turned back on")
let nightScrub = GardenLighting.sample(hourValue: 22, mode: .auto)
expect(nightScrub.lantern && abs(nightScrub.lanternIntensity - 165) < 0.001, "scrubbed night keeps lantern 165")
expect(abs(nightScrub.ambientIntensity - 40) < 0.001, "scrubbed night keeps ambient 40")
expect(abs(nightScrub.sunIntensity - 50) < 0.001, "scrubbed night keeps moon 50")
expect(abs(nightScrub.lampIntensity - 120) < 0.001, "scrubbed night keeps lampposts 120")
expect(abs(nightScrub.exposureOffset + 0.65) < 0.001, "scrubbed night keeps exposure")
expect(nightScrub.fireflyOpacity > 0.9, "scrubbed night keeps fireflies")
let liveNight = GardenLighting.sample(hour: 22, minute: 0)
expect(liveNight.lanternIntensity == nightScrub.lanternIntensity, "live night matches slider night")
let noonScrub = GardenLighting.sample(hourValue: 12)
expect(!noonScrub.lantern && noonScrub.fireflyOpacity == 0, "noon scrub hides lanterns and fireflies")
expect(GardenDayLife.opacity(sample: noonScrub, evenLight: false) == 1, "noon scrub keeps daytime life")
expect(GardenTimeOfDay.fogDensity(hour: 22, evenLight: false) < 0.02, "night fog stays thin")
expect(GardenTimeOfDay.fogDensity(hour: 12, evenLight: true) < 0.01, "even light fog stays thin")

var lock = GardenLock()
expect(!lock.locked && !lock.pausesRoutine, "routine starts unlocked")
lock.lock(.teaChair)
expect(lock.locked && lock.pausesRoutine && lock.locksToChair, "tea chair lock pauses the routine")
expect(lock.spot?.waypoint == "wp_chair", "tea lock walks to the chair waypoint")
let lockedItems = GardenClickMenu.items(lock: lock)
let move = lockedItems.first { $0.title == "Move & Lock Here" }
expect(move?.children.contains { $0.title == "Tea Chair" && $0.checked } == true, "locked tea chair is checked")
expect(lockedItems.contains { $0.title == "Resume Calm Routine" && $0.enabled }, "resume is enabled while locked")
expect(lockedItems.first { $0.title == "Emotes" }?.children.map(\.title) == [
    "Sunrise Salutation", "Look Around", "Gentle Sway (Dance)", "Laugh", "Shrug", "Sad", "Bow",
], "click menu lists the requested emotes")
expect(lockedItems.first { $0.title == "Idle Actions" }?.children.map(\.title) == [
    "Chin Rub", "Straighten Dress", "Look Around", "Check Nails", "Stretch", "Yawn",
], "click menu lists the six idle actions")
lock.stayPut()
expect(lock.spot == .here, "stay put locks the current spot")
expect(lock.handback() == .here, "locked handback returns to the held spot")
lock.unlock()
expect(!lock.locked && lock.handback() == nil, "resume clears the lock")
let unlockedItems = GardenClickMenu.items(lock: lock)
expect(unlockedItems.contains { $0.title == "Resume Calm Routine" && !$0.enabled },
       "resume stays disabled while unlocked")
lock.lock(.vintageRadio)
expect(lock.spot?.occupyAnchor == "radio_stand", "radio lock uses the radio stand")
lock.lock(.chaiseLounge)
expect(lock.spot?.seatedClip == "sit_lounge_read", "chaise lock sits on the lounge")
lock.lock(.center)
expect(lock.spot?.waypoint == "wp_center", "center lock uses the lawn waypoint")

var mix = GardenAmbience()
expect(mix.isSilent && mix.rain == 0 && mix.breeze == 0 && mix.wildlife == 0, "ambience starts silent")
mix.setRain(1.4)
expect(mix.rain == 1 && mix.showsRain, "rain clamps to 100% and shows streaks")
mix.setBreeze(-0.2)
expect(mix.breeze == 0, "breeze clamps to silent")
mix.setWildlife(0.35)
expect(abs(mix.wildlife - 0.35) < 0.0001, "wildlife stores a partial level")
expect(!GardenAmbience.wildlifeIsNight(hour: 11, evenLight: false), "late morning uses birds")
expect(GardenAmbience.wildlifeIsNight(hour: 21, evenLight: false), "night uses crickets")
expect(!GardenAmbience.wildlifeIsNight(hour: 21, evenLight: true), "even light keeps daytime birds")
expect(GardenAmbience.rainVisualOpacity(0) == 0, "zero rain hides streaks")
expect(GardenAmbience.rainVisualOpacity(1) > 0.3, "full rain shows translucent streaks")

let swayOn = GardenSway.Context(
    enabled: true, musicPlaying: true, standingIdle: true, lockedToChair: false,
    focusActive: false, chatting: false, clipAvailable: true)
expect(GardenSway.shouldSway(swayOn), "music sway plays while standing idle")
var swayChair = swayOn
swayChair.lockedToChair = true
expect(!GardenSway.shouldSway(swayChair), "locked chair blocks sway")
var swayFocus = swayOn
swayFocus.focusActive = true
expect(!GardenSway.shouldSway(swayFocus), "focus timer blocks sway")
var swayChat = swayOn
swayChat.chatting = true
expect(!GardenSway.shouldSway(swayChat), "chat blocks sway")
var swayOff = swayOn
swayOff.enabled = false
expect(!GardenSway.shouldSway(swayOff), "toggle off blocks sway")
var swayQuiet = swayOn
swayQuiet.musicPlaying = false
expect(!GardenSway.shouldSway(swayQuiet), "silence returns Vera to idle")
expect(GardenSway.clip(available: false) == "idle", "missing dance clip falls back to idle")
expect(GardenSway.defaultOn, "sway to music starts on")
expect(GardenEmotes.loops("dance"), "dance clip loops while music plays")

expect(GardenTeaSip.shouldSchedule(clip: "sit_chair_tea", sipping: false, clipAvailable: true),
       "tea sip schedules while seated")
expect(!GardenTeaSip.shouldSchedule(clip: "sit_chair_tea", sipping: true, clipAvailable: true),
       "tea sip does not overlap itself")
expect(!GardenTeaSip.shouldSchedule(clip: "idle", sipping: false, clipAvailable: true),
       "standing Vera does not sip")
expect(!GardenTeaSip.shouldSchedule(clip: "sit_chair_tea", sipping: false, clipAvailable: false),
       "missing sip clip is skipped")
expect(GardenTeaSip.delay(pick: 0) >= 45 && GardenTeaSip.delay(pick: 0) <= 90, "first sip waits 45-90s")
expect(GardenTeaSip.delay(pick: 45) >= 45 && GardenTeaSip.delay(pick: 90) <= 90, "later sips stay in range")
expect(GardenTeaSip.restClip == "sit_chair_tea", "sip returns to the tea sit")
expect(!GardenEmotes.loops(GardenTeaSip.clipID), "tea sip is a one-shot")

expect(GardenWardrobe.preset(raw: nil) == .classicCream, "wardrobe defaults to classic cream")
expect(GardenWardrobe.preset(raw: "sageGarden") == .sageGarden, "sage preset restores from defaults")
expect(GardenWardrobe.Preset.classicCream.textureFile == nil, "classic cream keeps the bundled texture")
expect(GardenWardrobe.Preset.dustyRose.textureFile == "vera_dress_rose.png", "rose texture name")
expect(GardenWardrobe.textureFiles.count == 4, "four swap textures")
expect(GardenWardrobe.Preset.allCases.map(\.menuTitle) == [
    "Classic Cream", "Sage Garden", "Dusty Rose", "Midnight Velvet", "Terracotta Linen",
], "dress picker titles")

expect(GardenCat.defaultVisible, "garden cat starts visible")
expect(!GardenCat.shouldRender(assetPresent: false, visible: true), "missing cat usdz draws nothing")
expect(GardenCat.shouldRender(assetPresent: true, visible: true), "present cat draws when toggled on")
expect(!GardenCat.shouldRender(assetPresent: true, visible: false), "hide toggle removes the cat")
expect(abs(GardenCat.position.x + 1.25) < 0.001 && abs(GardenCat.position.z - 1.35) < 0.001, "cat sits by the tea corner")
expect(GardenCat.breathScale(at: 0) >= 0.999 && GardenCat.breathScale(at: 0) <= 1.001, "breath starts at rest")
expect(GardenCat.breathScale(at: GardenCat.breathDuration / 2) > 1.02, "breath peaks near 1.025")
let pet = GardenCat.petReaction()
expect(pet.purr && pet.heart && pet.toast.contains("purrs"), "petting the cat purrs and toasts")

expect(GardenMusicPanel.clampVolume(140) == 100, "volume clamps high")
expect(GardenMusicPanel.clampVolume(-4) == 0, "volume clamps low")
let silent = GardenMusicPanel.Snapshot(
    title: "Jazz", active: false, source: .radio, volume: 80, stations: [])
expect(GardenMusicPanel.nowPlayingTitle(silent) == "Nothing playing", "idle card title")
let live = GardenMusicPanel.Snapshot(
    title: "Night Garden", active: true, source: .spotify, volume: 55,
    stations: GardenMusicPanel.pills(from: [("a", "Lofi")]))
expect(GardenMusicPanel.nowPlayingTitle(live) == "Night Garden", "active card shows the track")
expect(live.stations.first?.name == "Lofi", "station pills keep names")
expect(GardenMusicPanel.Source.radio.menuTitle == "Radio", "radio source title")

expect(GardenRoster.character(raw: nil) == .vera, "character defaults to Vera")
expect(GardenRoster.stage(raw: nil) == .teaGarden, "stage defaults to Tea Garden")
expect(GardenRoster.character(raw: "mia") == .mia, "Mia restores from defaults")
expect(GardenRoster.stage(raw: "synthwaveApartment") == .synthwaveApartment, "apartment restores from defaults")
expect(GardenRoster.Character.vera.readingPropFile == "prop_hinged_book.usdz", "Vera reads the hinged book")
expect(GardenRoster.Character.mia.readingPropFile == "prop_tablet.usdz", "Mia reads the tablet")
expect(GardenRoster.Character.vera.readingPropFile == "prop_hinged_book.usdz"
        && GardenRoster.Stage.synthwaveApartment.isOutdoor == false,
       "reading prop follows character, not stage")
expect(GardenRoster.Character.mia.readingPropFile == "prop_tablet.usdz"
        && GardenRoster.Stage.teaGarden.isOutdoor,
       "Mia keeps the tablet in the tea garden")
expect(GardenRoster.Stage.teaGarden.showsFireflies && GardenRoster.Stage.teaGarden.showsDayLife
        && GardenRoster.Stage.teaGarden.showsLanterns, "tea garden keeps outdoor atmosphere")
expect(!GardenRoster.Stage.synthwaveApartment.showsFireflies
        && !GardenRoster.Stage.synthwaveApartment.showsDayLife
        && !GardenRoster.Stage.synthwaveApartment.showsLanterns,
       "apartment hides outdoor lanterns, fireflies, and daytime life")
expect(GardenRoster.Character.vera.dressPickerEnabled, "dress picker stays available for Vera")
expect(!GardenRoster.Character.mia.dressPickerEnabled, "dress picker hides for Mia")
expect(GardenRoster.clipFile(character: .mia, veraFile: "vera_idle_chin_rub.usdz") == "mia_idle_chin_rub.usdz",
       "Mia uses the matching idle fidget clip")
expect(GardenRoster.clipFile(character: .mia, veraFile: "vera_idle.usdz") == "mia_idle.usdz",
       "Mia idle clip swaps the prefix")
expect(GardenRoster.clipFile(character: .vera, veraFile: "vera_emote_dance.usdz") == "vera_emote_dance.usdz",
       "Vera dance clip stays on the Vera prefix")
let suite = "veraCity.roster.test"
let defaults = UserDefaults(suiteName: suite)!
defaults.removePersistentDomain(forName: suite)
GardenRoster.persist(GardenRoster.Selection(character: .mia, stage: .synthwaveApartment), defaults: defaults)
let restored = GardenRoster.restore(defaults: defaults)
expect(restored.character == .mia && restored.stage == .synthwaveApartment, "character and stage persist independently")
GardenRoster.persist(GardenRoster.Selection(character: .vera, stage: .synthwaveApartment), defaults: defaults)
let mixed = GardenRoster.restore(defaults: defaults)
expect(mixed.character == .vera && mixed.stage == .synthwaveApartment, "Vera can stand in the apartment")
defaults.removePersistentDomain(forName: suite)
let nightIndoor = GardenLighting.indoorSample(from: GardenLighting.sample(hour: 22, minute: 0), evenLight: false)
expect(nightIndoor.ambientIntensity >= 140, "apartment night stays readable")
expect(!nightIndoor.lantern && nightIndoor.fireflyOpacity == 0, "apartment night hides garden lanterns and fireflies")
expect(nightIndoor.sunIntensity > 0 && nightIndoor.ambientIntensity > 0, "apartment night is never pitch black")
let evenIndoor = GardenLighting.indoorSample(from: GardenLighting.evenStudio, evenLight: true)
expect(evenIndoor.ambientIntensity < 500, "apartment even light does not wash out")
let apartmentURL = GardenAssetPaths.layoutURL(
    stage: .synthwaveApartment, bundleResource: nil, cwd: cwd)
expect(apartmentURL != nil, "apartment layout is on disk")
if let apartmentURL {
    let apartment = try! GardenLayout.load(from: apartmentURL)
    expect(apartment.validate().isEmpty, "apartment layout validates: \(apartment.validate())")
    expect(apartment.lampposts.isEmpty, "apartment layout has no garden lampposts")
    expect(apartment.anchors["tablet_rest"] != nil, "apartment layout includes tablet_rest")
    expect(apartment.waypoints["wp_center"] != nil, "apartment keeps the garden waypoint graph")
}
expect(GardenClickMenu.items(lock: GardenLock(), character: .mia).first?.title == "Mia",
       "click menu title follows the selected character")

expect(GardenPrompts.inputPlaceholder(.mia) == "Ask Mia…", "Mia placeholder replaces Vera")
expect(GardenPrompts.windowTitle(.mia) == "Mia City", "Mia window title")
expect(GardenPrompts.senderLabel(.mia) == "Mia", "Mia sender label")
expect(GardenPrompts.replaceVera("Talk to Vera…", with: .mia) == "Talk to Mia…", "visible Vera strings become Mia")
expect(GardenPrompts.replaceVera("Talk to Vera…", with: .vera) == "Talk to Vera…", "Vera strings stay Vera")
expect(GardenPrompts.personaID(for: .mia) == "mia", "Mia persona id")
let promptSuite = "veraCity.prompt.test"
let promptDefaults = UserDefaults(suiteName: promptSuite)!
promptDefaults.removePersistentDomain(forName: promptSuite)
GardenPrompts.save("Stay curious.", for: .mia, defaults: promptDefaults)
GardenPrompts.save("Stay warm.", for: .vera, defaults: promptDefaults)
expect(GardenPrompts.load(.mia, defaults: promptDefaults) == "Stay curious.", "Mia prompt persists")
expect(GardenPrompts.load(.vera, defaults: promptDefaults) == "Stay warm.", "Vera prompt persists separately")
promptDefaults.removePersistentDomain(forName: promptSuite)

expect(GardenApartmentFiller.isVisible(stage: .synthwaveApartment), "apartment filler shows in the apartment")
expect(!GardenApartmentFiller.isVisible(stage: .teaGarden), "apartment filler hides in the tea garden")
expect(GardenApartmentFiller.rootName == "apartmentRoot", "apartment filler root name")
expect(abs(GardenApartmentFiller.rugY - 0.004) < 0.0001, "rug sits just above the floor")
expect(abs(GardenApartmentFiller.rugWidth - 3.2) < 0.0001 && abs(GardenApartmentFiller.rugDepth - 2.2) < 0.0001,
       "rug is 3.2 by 2.2 m")
expect(abs(GardenApartmentFiller.lavaY - 0.73) < 0.0001, "lava lamp sits on the table")
expect(GardenApartmentFiller.lavaBlobCount >= 4 && GardenApartmentFiller.lavaBlobCount <= 5, "four or five lava blobs")
expect(abs(GardenApartmentFiller.lavaLightIntensity - 145) < 0.0001, "lava lamp light intensity")
expect(GardenApartmentFiller.pulseCount >= 6 && GardenApartmentFiller.pulseCount <= 8, "six to eight circuit pulses")
expect(GardenApartmentFiller.circuitSegments.count >= 4, "circuit traces run the apartment perimeter")
expect(GardenApartmentFiller.circuitSegments.allSatisfy {
    GardenApartmentFiller.isOnFloor($0.start) && GardenApartmentFiller.isOnFloor($0.end)
}, "circuit traces stay on the apartment floor")

let characterHighlight = GardenButtonHighlight.highlight(group: "character", selected: "mia")
expect(characterHighlight["mia"] == true && characterHighlight["vera"] == false, "character buttons are exclusive")
let stageHighlight = GardenButtonHighlight.highlight(group: "stage", selected: "synthwaveApartment")
expect(stageHighlight["synthwaveApartment"] == true && stageHighlight["teaGarden"] == false, "stage buttons are exclusive")
expect(!GardenButtonHighlight.actionRemainsHighlighted("Reset Camera"), "Reset Camera does not stay highlighted")
expect(!GardenButtonHighlight.actionRemainsHighlighted("Laugh"), "Laugh does not stay highlighted")

let gardenTheme = GardenTheme.tokens(for: .teaGarden)
expect(gardenTheme.fontKind == .rounded && gardenTheme.usesPillButtons, "tea garden uses rounded pill buttons")
expect(abs(gardenTheme.cornerRadius - 14) < 0.0001, "tea garden corner radius")
expect(gardenTheme.background == GardenTheme.rgb(0xF3F7F1), "tea garden sage-cream background")
expect(gardenTheme.text == GardenTheme.rgb(0x1F2D24), "tea garden forest-charcoal text")
expect(gardenTheme.accentAlt == GardenTheme.rgb(0xD9899A), "tea garden includes a soft pink accent")
expect(gardenTheme.border == GardenTheme.rgb(0xD9899A), "tea garden borders use the pink accent")
let lightingHighlight = GardenButtonHighlight.highlight(group: "lighting", selected: "night")
expect(lightingHighlight["night"] == true && lightingHighlight["day"] == false, "lighting buttons are exclusive")
let apartmentTheme = GardenTheme.tokens(for: .synthwaveApartment)
expect(apartmentTheme.fontKind == .tech && !apartmentTheme.usesPillButtons, "apartment uses blocky tech type")
expect(apartmentTheme.cornerRadius <= 2, "apartment buttons stay sharp")
expect(apartmentTheme.background == GardenTheme.rgb(0x0B0B14), "apartment deep black background")
expect(apartmentTheme.accent == GardenTheme.rgb(0x00E5FF), "apartment neon cyan accent")
expect(apartmentTheme.text == GardenTheme.rgb(0xEAF8FF), "apartment ice-white text")

let tokenRoot = FileManager.default.temporaryDirectory.appendingPathComponent("vera-city-spotify-tokens-\(UUID().uuidString)")
expect(SpotifyTokenFile.save("{\"refreshToken\":\"abc\"}", base: tokenRoot), "spotify token file saves")
expect(SpotifyTokenFile.load(base: tokenRoot) == "{\"refreshToken\":\"abc\"}", "spotify token file loads silently")
expect(SpotifyTokenFile.permissions(of: SpotifyTokenFile.directory(base: tokenRoot)) == 0o700, "token directory is 0700")
expect(SpotifyTokenFile.permissions(of: SpotifyTokenFile.fileURL(base: tokenRoot)) == 0o600, "token file is 0600")
expect(SpotifyTokenFile.saveRecord(
    SpotifyTokenFile.Record(clientID: "abc", accessToken: "tok", refreshToken: "ref", expiresAt: nil),
    base: tokenRoot), "spotify credential record saves")
expect(SpotifyTokenFile.loadRecord(base: tokenRoot)?.clientID == "abc", "spotify client ID stays in the token file")
expect(SpotifyTokenFile.loadRecord(base: tokenRoot)?.refreshToken == "ref", "spotify refresh token stays in the token file")
try? FileManager.default.removeItem(at: tokenRoot)

expect(GardenPetSync.spriteCharacter(for: .vera) == "vera", "minimized pet follows Vera")
expect(GardenPetSync.spriteCharacter(for: .mia) == "mia", "minimized pet follows Mia")
expect(GardenPetSync.spriteDirectory(for: .vera) == "characters/vera", "Vera desktop sprites")
expect(GardenPetSync.spriteDirectory(for: .mia) == "body_sprites", "Mia desktop sprites")
expect(FileManager.default.fileExists(atPath: cwd.appendingPathComponent("characters/vera/neutral.png").path),
       "Vera desktop sprite is in the repo")
expect(FileManager.default.fileExists(atPath: cwd.appendingPathComponent("body_sprites/neutral.png").path),
       "Mia desktop sprite is in the repo")

let profileTitles = GardenDesktopMenu.profileTitles(roster: [])
expect(profileTitles.contains("default"), "empty profile roster still lists default")
expect(profileTitles.contains("Vera Prompt…") && profileTitles.contains("Mia Prompt…"),
       "Profile opens the character prompt editors")
expect(profileTitles.contains("Character Settings…"), "Profile opens character settings")
let presetTitles = GardenDesktopMenu.presetTitles(saved: ["Local Ollama"])
expect(presetTitles.contains("Default") && presetTitles.contains("Local Ollama"),
       "Model Presets lists saved presets")
expect(presetTitles.contains("Set Up Model…") && presetTitles.contains("New Preset…"),
       "Model Presets can open setup and add a preset")

for phrase in HelpContent.requiredPhrases {
    expect(HelpContent.veraCity.contains(phrase), "help mentions \(phrase)")
}

print("companion tests passed")
