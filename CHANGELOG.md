# Changelog

## 2026-08-16
- She can speak through any OpenAI-shaped `/v1/audio/speech` server (Kokoro), not just Voicebox: same address field, same voice menu, told apart by the `kokoro:` prefix on the chosen voice. Vera now defaults to `kokoro:bf_isabella`.
- Added **Voice ▸ Endpoints…**: one window for the three local servers — voice, speech and model — each with a launch command, an address and what to pick from it. Commands run in your login shell, start when Hermes needs them, stop when Hermes quits, and are skipped when something is already listening on the address, so a server started by hand is never doubled.
- `LocalServer` is keyed by which server it is and moved to its own file — it held one process, and the voice servers would have terminated the model one.
- Removed the shadow ellipse everywhere — widget, web app and the Linux port — along with `shadowShrink` and the `jumps` flag that drove it. Vera's new stance is wider than the 160px ellipse pinned under her, so it no longer sat where her feet do.
- Vera's idle rebuilt from the 77-frame render at full frame rate: frames 3–60 as a 58-cell strip, playing 3→53, holding, blinking 54↔60 three times a minute apart, then running the whole gesture backwards. New `play`/`blink`/`blinks`/`hold` block in characters.json expands to the timeline in all three renderers; check in `Widget/Tests/main.swift`.
- Idle strips may now be a grid rather than one row: 58 cells at 296px would be past the 16384px a texture may be. `cols` in the manifest, `--cols` on tools_build_video_idle.py, and `--alpha` there for frames that arrive cut out already.
- Fixed the login-password prompt on every build: `tools_signing_setup.sh` set the key's partition list with `-k ""` and swallowed the failure, so codesign was never actually allowed through. Now prompts once via `security`, and re-running the script repairs an existing identity instead of exiting early.
- Fixed the wake word going nowhere: a bare wake word armed the end-of-speech timer with the thinking gap (sub-second by default), so it sent an empty command and restarted the recogniser mid-sentence, throwing the question away. An empty command now waits at least 4s for real words.
- Voice commands now survive the recogniser's punctuation: trailing `.`/`?`/`!` no longer blocks command matching or the "over" end phrase; curly apostrophes straightened. Check in `tests/voice/main.swift`.
- Added CHANGELOG.md and CLAUDE.md rule requiring all changes be logged here.
