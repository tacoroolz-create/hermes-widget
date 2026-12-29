# Vera City garden assets

Source-of-truth glTF 2.0 binary (`.glb`) models for the Vera City tea garden. These files are ready for Milestone 1 Blender assembly and Y-up meter-scale `.usdz` export for SceneKit.

## Files

| Path | Size | Tris | Textures |
| --- | ---: | ---: | --- |
| `garden/tea_garden_stage.glb` | 3.09 MB | 54,999 | 2048 JPEG PBR |
| `props/tea_table.glb` | 0.99 MB | 25,000 | 1024 JPEG PBR |
| `props/garden_chair.glb` | 1.04 MB | 25,000 | 1024 JPEG PBR |
| `props/chaise_lounge.glb` | 1.56 MB | 25,000 | 2048 JPEG PBR |
| `props/side_stool.glb` | 0.53 MB | 12,000 | 1024 JPEG PBR |
| `props/vintage_radio.glb` | 0.95 MB | 12,000 | 2048 JPEG PBR |
| `props/teapot.glb` | 0.46 MB | 12,000 | 1024 JPEG PBR |
| `props/teacup.glb` | 0.49 MB | 12,252 | 1024 JPEG PBR |
| `props/hinged_book.glb` | 0.68 MB | 1,972 | 1024 JPEG albedo, 512 JPEG normals |

## Origin convention

All models use glTF 2.0 **Y-up**, with the bottom of the mesh resting at **Y = 0**. Seed3D props are centered on **X/Z**. `hinged_book.glb` is authored around the spine pivot rather than the geometric center.

## `teacup.glb`

Includes a separate **`TeaLiquid`** node: an amber tea disc (`AmberTea` material) sitting inside the cup.

## `hinged_book.glb`

Node hierarchy:

```
BookRoot
├── BookSpine
├── BookHalf_Left    # front cover / top half
└── BookHalf_Right
```

The book opens by rotating a half around the spine along local glTF **Z**.
