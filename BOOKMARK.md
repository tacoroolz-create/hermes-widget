# Vera Agent — Bookmark

## Where we stopped

Today’s intended work is complete. The Mia PS1 modeling experiment is paused until Blender is available. Do not continue iterating on the custom Python rasterizer unless Charles explicitly asks.

No work was committed. The repository remains on `voice-assistant` with existing user WIP and the new uncommitted changes. Preserve that WIP; do not use blanket checkout/restore operations.

## Completed and verified

- Native deterministic SQLite memory, follow-ups, character-voiced phrasing, Memory UI.
- Embedded Spotify Web Playback SDK output, transport, volume, wake ducking and guarded resume.
- Stable microphone/speech permission signing and required entitlements.
- Native OpenRouter image generation, explicit commands, model selection, monthly ledger, reservations and conservative conversational image proposals.
- A real generated image was successfully saved and reconciled in the ledger. The failed missing-key attempt cost $0; the successful request recorded actual cost $0.0387357.
- Music generation remains deliberately deferred.

## Mia PS1 — paused for Blender

The active `characters/mia-ps1/` assets were not replaced. All experiments are separate previews:

- `tools_ps1_char_v2.py` and `characters/mia-ps1-v2/`: initial compact-proportion experiment; too stocky/chibi.
- `tools_ps1_char_v3.py` and `characters/mia-ps1-v3/`: measured against Tron’s game models; body proportions closer, but the triangular Tron hairstyle was not wanted.
- `tools_ps1_char_v4.py` and `characters/mia-ps1-v4/`: restored Mia’s original long hair, staggered the feet, enlarged boots/hands and lengthened arms. This is the latest rasterizer preview, not an approved replacement.

Useful review files:

- `mia-ps1-v2-comparison.png`
- `mia-ps1-v3-reference-comparison.png`
- `mia-ps1-v4-comparison.png`
- `mia-ps1-v4-turntable.png`

Reference supplied by Charles:
https://www.legends-station.com/?id=character-tron-bonne

### Art-direction decisions to retain

- Mia and Vera use Tron Bonne as a **proportion/reference direction**, not a literal hairstyle or costume replacement.
- Mubaba uses Roll Caskett; Pip uses MegaMan Volnutt.
- Preserve Mia’s original long hairstyle and blue/white/gold identity.
- Tron’s game models have long slim legs, a narrow elongated torso, substantial gloves and fitted boots; “make it chibi” is not the right shortcut.
- A natural separated/staggered stance, readable hands/feet and adequate arm length matter.
- The custom-rasterizer results still did not reach the desired quality. Resume in Blender rather than spending more time on v5 raster geometry.

### When resuming

1. Make Blender available and verify its version/headless operation.
2. Preserve the active roster and current assets; build a separate Blender preview.
3. Establish the neutral model and natural stance first, with an eight-view review.
4. Keep PS1 constraints intentional: low-poly geometry, small textures, affine-style mapping/vertex snapping where appropriate, and restrained dithering.
5. Regenerate expressions/animations only after Charles approves the base model.
6. Replace active artwork only with explicit visual approval.
