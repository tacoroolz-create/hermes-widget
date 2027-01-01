#!/usr/bin/env bash
#
# Everything with a check next to it, in one run.
#
# No frameworks and no runner — every file here is `python3 <file>` or a swiftc
# invocation, and this script exists only so the Swift one does not have to be
# typed from memory as its file list grows.
set -uo pipefail
cd "$(dirname "$0")"

FAILED=()

run() {
	printf "%-30s " "$1"
	if out=$(eval "$2" 2>&1); then
		echo "ok"
	else
		echo "FAILED"
		echo "$out" | tail -15 | sed 's/^/    /'
		FAILED+=("$1")
	fi
}

run "serve.py"            "python3 test_serve.py"
run "security guards"     "python3 test_security.py"
run "user characters"     "python3 test_user_characters.py"
run "byok / direct"       "python3 test_direct_backend.py"
run "provider parity"     "python3 test_provider_parity.py"
run "claude backend"      "python3 test_claude_backend.py"
run "claude lifecycle"    "python3 test_claude_lifecycle.py"
run "character builder"   "python3 test_build_char.py"
run "idle strip"          "python3 test_idle_strip.py"
run "memory extraction"   "python3 test_memory_extractor.py"
run "idle anchor"         "python3 test_idle_anchor.py"

if command -v node >/dev/null 2>&1; then
	run "slash commands"  "node test_commands.js"
	run "spotify player js" "node test_spotify_player.js"
else
	printf "%-30s %s\n" "slash commands" "skipped (no node)"
fi

# The pure functions in the Swift sources: wake-word parsing, the markdown
# strip, WAV framing, Voicebox URL joining, the per-character voice fallback and
# the character slug. Compiled against only the files they need, so this stays
# fast and does not drag AppKit in.
#
# The intent harness and the playlist parser do not need AppKit either, so
# they run wherever swiftc exists. The widget units below need the Apple
# SDK (Voice.swift imports Speech), which a Linux checkout does not have.
mkdir -p build
if command -v swiftc >/dev/null 2>&1; then
	run "intent harness" "swiftc -o build/intent_test \
		tests/intent/main.swift \
		Widget/Sources/VoiceCommands.swift \
		Widget/Sources/SpeechMatch.swift \
		Widget/Sources/FocusTime.swift \
		Widget/Sources/Calc.swift && build/intent_test"
	# `enum Character` in this file is the app's roster type. Compiling it
	# beside SpeechMatch is what catches an unqualified Swift.Character.
	run "character shadow" "swiftc -o build/shadow_test \
		tests/shadow/main.swift \
		Widget/Sources/SpeechMatch.swift && build/shadow_test"
	run "focus clock" "swiftc -o build/focus_test \
		tests/focus/main.swift \
		Widget/Sources/FocusTime.swift \
		Widget/Sources/SpeechMatch.swift && build/focus_test"
	# FocusTime.mentionsFocus calls SpeechMatch. The fidget loader only needs
	# FocusFrames from that file, so SpeechMatch has to be on the compile line.
	run "idle fidgets" "swiftc -o build/fidget_test \
		tests/fidget/main.swift \
		Widget/Sources/IdleFidgets.swift \
		Widget/Sources/FocusTime.swift \
		Widget/Sources/SpeechMatch.swift && build/fidget_test"
	# Layout only. ThoughtMenuWindow.swift is AppKit, and this file never
	# mentions Character, so the roster enum cannot shadow Swift.Character.
	run "thought menu" "swiftc -o build/thought_test \
		tests/thought/main.swift \
		Widget/Sources/ThoughtLayout.swift && build/thought_test"
	# Foundation only. The app's Character enum is not in this compile.
	run "idle cycle" "swiftc -o build/idlecycle_test \
		tests/idlecycle/main.swift \
		Widget/Sources/IdleCycle.swift && build/idlecycle_test"
	run "menu screen" "swiftc -o build/menuscreen_test \
		tests/menuscreen/main.swift \
		Widget/Sources/MenuPlacement.swift \
		Widget/Sources/ThoughtLayout.swift && build/menuscreen_test"
	# Foundation only: layout JSON, waypoint graph, garden state, 24h lighting.
	run "vera city voice menu" "swiftc -o build/voicemenu_test \
		tests/voicemenu/main.swift \
		Widget/Sources/VeraCityVoiceMenu.swift && build/voicemenu_test"
	run "vera city garden" "swiftc -o build/garden_test \
		tests/garden/main.swift \
		Widget/Sources/GardenMath.swift \
		Widget/Sources/GardenLayout.swift \
		Widget/Sources/GardenPath.swift \
		Widget/Sources/GardenLighting.swift \
		Widget/Sources/GardenStateMachine.swift \
		Widget/Sources/GardenLocomotion.swift \
		Widget/Sources/GardenEmotes.swift \
		Widget/Sources/GardenLantern.swift \
		Widget/Sources/GardenFireflies.swift \
		Widget/Sources/GardenDayLife.swift \
		Widget/Sources/GardenRoutine.swift \
		Widget/Sources/GardenTimeOfDay.swift \
		Widget/Sources/GardenRoster.swift \
		Widget/Sources/GardenAssetPaths.swift && build/garden_test"
	run "vera city companion" "swiftc -o build/companion_test \
		tests/companion/main.swift \
		Widget/Sources/GardenMath.swift \
		Widget/Sources/GardenLayout.swift \
		Widget/Sources/GardenPath.swift \
		Widget/Sources/GardenLighting.swift \
		Widget/Sources/GardenTimeOfDay.swift \
		Widget/Sources/GardenCamera.swift \
		Widget/Sources/GardenLock.swift \
		Widget/Sources/GardenClickMenu.swift \
		Widget/Sources/GardenAmbience.swift \
		Widget/Sources/GardenSway.swift \
		Widget/Sources/GardenTeaSip.swift \
		Widget/Sources/GardenWardrobe.swift \
		Widget/Sources/GardenCat.swift \
		Widget/Sources/GardenMusicPanel.swift \
		Widget/Sources/GardenLocomotion.swift \
		Widget/Sources/GardenEmotes.swift \
		Widget/Sources/GardenFireflies.swift \
		Widget/Sources/GardenDayLife.swift \
		Widget/Sources/GardenRoster.swift \
		Widget/Sources/GardenPrompts.swift \
		Widget/Sources/GardenTheme.swift \
		Widget/Sources/GardenApartmentFiller.swift \
		Widget/Sources/SpotifyTokenFile.swift \
		Widget/Sources/GardenPetSync.swift \
		Widget/Sources/GardenDesktopMenu.swift \
		Widget/Sources/HelpContent.swift \
		Widget/Sources/GardenAssetPaths.swift && build/companion_test"
	run "stream parser" "swiftc -o build/stream_test \
		tests/stream/main.swift \
		Widget/Sources/StreamList.swift && build/stream_test"
	# Sprite.swift names IdleCycle. Leave it off this list and the Mac
	# unit build stops with "cannot find type IdleCycle".
	run "swift units" "swiftc -o build/voice_test \
		Widget/Sources/Voice.swift \
		Widget/Sources/FormantLipSync.swift \
		Widget/Sources/AudioDevice.swift \
		Widget/Sources/SpeechService.swift \
		Widget/Sources/Voicebox.swift \
		Widget/Sources/Character.swift \
		Widget/Sources/CharacterSettings.swift \
		Widget/Sources/Sprite.swift \
		Widget/Sources/IdleCycle.swift \
		Widget/Sources/LocalServer.swift \
		Widget/Sources/Support.swift \
		Widget/Sources/CharacterPipeline.swift \
		Widget/Sources/Keychain.swift \
		Widget/Sources/Settings.swift \
		Widget/Sources/ProxyProcess.swift \
		Widget/Sources/DirectProvider.swift \
		Widget/Sources/SpeechMatch.swift \
		Widget/Tests/main.swift && build/voice_test"
else
	printf "%-30s %s\n" "swift tests" "skipped (no swiftc)"
fi

# Native memory uses the real SQLite store against a temporary file. This tests
# eligibility and state transitions, not a mock of the follow-up algorithm.
run "native memory" "swiftc -o build/memory_test \
	Widget/Sources/Memory.swift \
	Widget/Sources/MemoryEngine.swift \
	tests/memory/main.swift && build/memory_test"

run "generation service" "swiftc -o build/generation_test \
	Widget/Sources/GenerationLedger.swift \
	Widget/Sources/OpenRouterImages.swift \
	Widget/Sources/Keychain.swift \
	tests/generation/main.swift && build/generation_test"

run "generation policy" "swiftc -o build/generation_policy_test \
	Widget/Sources/GenerationPolicy.swift \
	tests/generation_policy/main.swift && build/generation_policy_test"

run "spotify player" "swiftc -o build/spotify_test \
	Widget/Sources/SpotifyController.swift \
	Widget/Sources/SpotifyTokenFile.swift \
	Widget/Sources/SpotifyPlayerState.swift \
	Widget/Sources/SpeechMatch.swift \
	Widget/Sources/Keychain.swift \
	tests/spotify/main.swift && build/spotify_test"

# Spoken-command matching, and the parsers behind the keyless lookups: the
# dictionary, the quotes, Wikipedia, the forecast, and the sums answered here.
run "voice commands" "swiftc -o build/voice_cmds \
	tests/voice/main.swift \
	Widget/Sources/VoiceCommands.swift \
	Widget/Sources/SpeechMatch.swift \
	Widget/Sources/Net.swift \
	Widget/Sources/Define.swift \
	Widget/Sources/Quotes.swift \
	Widget/Sources/Wiki.swift \
	Widget/Sources/Weather.swift \
	Widget/Sources/Calc.swift \
	Widget/Sources/FocusTime.swift && build/voice_cmds"

# Podcast feed parsing (the enclosure, the show title, a body cut mid-character)
# and the saved list that holds stations and podcasts together.
run "podcast feeds" "swiftc -o build/podcast_test \
	tests/podcast/main.swift \
	Widget/Sources/Podcast.swift \
	Widget/Sources/Net.swift && build/podcast_test"

run "radio + favorites" "swiftc -o build/radio_test \
	tests/radio/main.swift \
	Widget/Sources/RadioController.swift \
	Widget/Sources/SpeechMatch.swift \
	Widget/Sources/StreamList.swift \
	Widget/Sources/Podcast.swift \
	Widget/Sources/Net.swift && build/radio_test"

echo
if [ ${#FAILED[@]} -eq 0 ]; then
	echo "all passed"
else
	echo "failed: ${FAILED[*]}"
	exit 1
fi
