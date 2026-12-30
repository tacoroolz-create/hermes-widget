# Mia apartment assets

Source-of-truth glTF 2.0 binary (`.glb`) models for Mia and her Vera City apartment. These files are ready for Blender assembly, character rigging, and Y-up meter-scale `.usdz` export for SceneKit.

## Files

| Path | Size | Tris | Textures |
| --- | ---: | ---: | --- |
| `character/mia_character.glb` | 4.97 MB | 38,000 | 3×2048 JPEG PBR |
| `apartment/mia_apartment_stage.glb` | 1.70 MB | 49,999 | 2×2048 JPEG PBR |
| `props/scifi_table.glb` | 0.69 MB | 19,999 | 2×1024 JPEG PBR |
| `props/scifi_chair.glb` | 0.74 MB | 20,000 | 2×1024 JPEG PBR |
| `props/scifi_lounge.glb` | 1.08 MB | 24,999 | 2×2048 JPEG PBR |
| `props/scifi_side_table.glb` | 0.48 MB | 12,000 | 2×1024 JPEG PBR |
| `props/boombox.glb` | 0.80 MB | 15,000 | 2×2048 JPEG PBR |
| `props/scifi_carafe.glb` | 0.45 MB | 12,000 | 2×1024 JPEG PBR |
| `props/scifi_mug.glb` | 0.47 MB | 12,000 | 2×1024 JPEG PBR |
| `props/tablet.glb` | 0.69 MB | 12,000 | 2×2048 JPEG PBR |

`scifi_chair.glb` is duplicated in-engine for the second chair.

## Placement

All models use glTF 2.0 **Y-up**, with the bottom of the mesh resting at **Y = 0**, **X/Z centered**, and **identity node transforms**.

- `mia_character.glb` is a Meshy v7.5 A-pose mesh facing **+Z**, boots at **Y = 0**, ready for rigging.
- `mia_apartment_stage.glb` is a cutaway stage with a darkened charcoal wall cap (`WallCapCharcoal`); floor/bottom at **Y = 0**.
- `scifi_mug.glb` keeps the warm amber tea surface inside the cup.
- `tablet.glb` is leveled flat with the screen facing **+Y** up.

## Validation

All 10 files pass Khronos glTF validation with **0 errors**. `mia_character.glb` has 1 tangent-generation info warning.
