# Asset licences — SmartCharge app

| Asset | Source | Licence |
|---|---|---|
| `brand/` (logo, wallbox mark) | Project's own artwork | Project licence |
| Digital Twin scene (EV + wallbox + cable), Demo Mode 2026-11-18 | **Self-drawn in code** — `lib/widgets/twin/run_scene.dart` (`RunScenePainter`, Flutter `CustomPainter`). Generic hatchback silhouette, no brand, model or logo. | Project licence |

No 3D model file (`.glb`) is bundled. The Twin scene is a 2.5D layered illustration with
parallax, drawn at runtime, so it works offline, adds no download and contains no
third-party artwork. See `Delivery/25_Demo_Mode_Guide.md` §"3D vs 2.5D" for the reasoning.
