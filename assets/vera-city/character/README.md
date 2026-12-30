# Vera character asset

Source-of-truth glTF 2.0 binary (`.glb`) mesh for Vera Trainer Milestone 1 rigging and Y-up meter-scale `.usdz` export for SceneKit.

## File

| Path | Size | Tris | Textures |
| --- | ---: | ---: | --- |
| `vera_character.glb` | 4.45 MB (4,445,008 bytes) | 40,000 | 3×2048 JPEG PBR |

## Source

Generated with Meshy v7.5 (`image_enhancement: true`, `pose_mode: "a-pose"`) from `vera_front_opt1_white.png`.

## Optimization

Decimated in Blender from 1,488,126 tris (51.20 MB) to 40,000 tris (4.45 MB). Coincident vertices were welded before decimation, so the mesh is a single closed, seam-free connected surface ready for rigging. There is no armature yet.

## Textures

Embedded 2048×2048 JPEG PBR maps: base color, metallic/roughness, and normal.

## Orientation and pivot

glTF 2.0 **Y-up**. Boots rest at **Y = 0**, the mesh is **X/Z centered**, and Vera faces **+Z**. The file has a single node with an identity transform. Height is ~1.90 units, matching Mia's scale convention.

## Validation

Khronos glTF validator reports **0 errors**.
