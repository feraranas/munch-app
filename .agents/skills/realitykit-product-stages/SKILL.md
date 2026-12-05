---
name: realitykit-product-stages
description: Build 3D hero-object scenes (product, badge, coin, wheel) in SwiftUI using RealityKit/RealityView on iOS 18+ - virtual camera over SwiftUI background, studio lights and shadows, baked keyframe choreography, particles, custom Metal materials, gestures, GPU instancing, ECS systems. Use when working with RealityView, RealityKit entities/components, or migrating from SceneKit, or when the user prefers RealityKit over SceneKit for new 3D work. Includes a source-verified SceneKit-to-RealityKit parity table and the documented hard gaps (shadow-only catcher, first-frame warmup, planar mirror reflections, mid-animation pose reads). Not for ARKit sessions or visionOS-only features.
license: MIT
metadata:
  author: project skill seeded from dembsky/PropMotion research
  version: 1.0.0
  source: references/realitykit-parity.md (verified 2026-08-05 against Apple docs)
---

# RealityKit product stages

Default framework for new 3D work in this project: **RealityKit**, not SceneKit.
SceneKit is soft-deprecated (entire framework marked deprecated at the 26.0 SDKs;
"unlikely to gain new capabilities", per Apple's migration article). RealityKit is
the fastest Apple-documented path to a polished hero actor composited over SwiftUI.

## Deployment baseline

- **iOS 18.0** is the working baseline: RealityView, virtual camera, image-based
  lighting (`ImageBasedLightComponent`, `EnvironmentResource(equirectangular:)`),
  `ParticleEmitterComponent`, `ShaderGraphMaterial`, `BlendShapeWeightsComponent`,
  `BillboardComponent`, `DynamicLightShadowComponent`, `GroundingShadowComponent`,
  `settable AnimationPlaybackController.time`, `stop(blendOutDuration:)`.
- Core animations/lights/raycast/meshes go back to iOS 13-15 (`SampledAnimation`,
  `FromToByAnimation`, `CustomMaterial`, `look(at:)`, `Scene.raycast`).
- **iOS 26 only**: `MeshInstancesComponent` (true GPU instancing),
  `GestureComponent`, `LowLevelMesh`/`LowLevelTexture` on visionOS.
- `CustomMaterial` is **iOS/macOS only** (never visionOS) - fine here, flag the cliff.

## Parity with the SceneKit recipes (condensed)

Full verified table with doc links: `references/realitykit-parity.md`.

| # | SceneKit pattern | RealityKit replacement | Min iOS | Parity |
|---|---|---|---|---|
| 1 | Transparent SCNView over SwiftUI | `RealityView` + `RealityViewCameraContent` + `RealityViewEnvironment.default` (uses SwiftUI background style) | 18.0 | partial |
| 2 | Shadow light + `.shadowOnly` catcher | `GroundingShadowComponent`, `DynamicLightShadowComponent`, `DirectionalLightComponent.Shadow` | 18.0 | partial |
| 3 | Programmatic 2:1 equirect env map | `EnvironmentResource(equirectangular:withName:)` + `ImageBasedLightComponent`/`Receiver`, `VirtualEnvironmentProbeComponent` | 18.0 | full |
| 4 | Baked CAKeyframeAnimation choreography | `AnimationResource`, `SampledAnimation`, `FromToByAnimation`, `AnimationGroup`, `AnimationPlaybackController` (settable `time`) | 15.0 core / 18.0 full | partial |
| 5 | First-frame warmup via `prepare()` | **none** - no prewarm API exists | n/a | missing |
| 6 | SCNParticleSystem | `ParticleEmitterComponent` (fixed evolution curves, no generic keypath controllers) | 18.0 | full |
| 7 | Shader modifiers + KVC uniforms | `CustomMaterial` (surface/geometry shaders), `ShaderGraphMaterial.setParameter`, `withMutableUniforms`, `BindTarget.parameter/.material` | 15.0 / 18.0 | full |
| 8 | SCNMorpher channels | `BlendShapeWeightsComponent` + `SampledAnimation(weightNames:frames:)` | 18.0 | full |
| 9 | Pan gestures, hit-testing, release velocity | `Gesture.targetedToEntity` + `InputTargetComponent` + `CollisionComponent`, `Scene.raycast` | 18.0 | full |
| 10 | ~40 shared-geometry nodes (swarm) | shared `MeshResource` per entity (18.0 fallback); real GPU instancing = `MeshInstancesComponent` | 26.0 | partial |
| 11 | Look-at / billboard constraints | `BillboardComponent`; continuous look-at = per-frame custom `System` calling `look(at:from:)` | 18.0 | partial |
| 12 | SCNFloor mirror reflections | **none** - no planar reflection API on iOS | n/a | missing |

## Hard gaps - plan around these before promising a feature

1. **True alpha compositing over arbitrary SwiftUI layers** is UNVERIFIED.
   `RealityViewEnvironment.default` is documented to use the view's background
   style, but docs never promise SCNView-clear-style transparency. Prototype this
   first in any product-stage spike; a skybox or opaque background is the fallback.
2. **No shadow-only catcher surface.** There is no `.shadowOnly` equivalent for a
   custom light rig over a transparent background. `GroundingShadowComponent` is
   the documented fallback; a custom catcher is unverified folklore.
3. **No first-frame warmup API.** No `prepare()`/precompile symbol exists in
   RealityKit. The zero-opacity early-reveal trick (`OpacityComponent`) is
   folklore, not API - measure the actual first-frame cost empirically.
4. **No presentation-node equivalent.** RealityKit has no documented way to read
   the mid-animation pose of a playing `AnimationResource`. For interruptible
   choreography: keep a pure pose function of your own, use the controller's
   settable `time` to sync state, crossfade with `blendFactor`, and hand off via
   `stop(blendOutDuration:)` (controller becomes invalid afterwards).
5. **No planar mirror reflections.** `SCNFloor` has no counterpart anywhere on
   iOS; environment probes reflect the static environment, never the actor.
   Do not promise a mirror floor.
6. **Constraints do not exist.** Anything SCNConstraint-like becomes an ECS
   `System` updating every frame.

## Working rules

- Prefer `RealityView` + components over any UIKit bridge; no AR session needed
  for a virtual product stage (`RealityViewCamera.virtual`).
- Size/framing is manual: `RealityView` has a flexible size and does not size to
  content - solve camera FOV against entity bounds yourself.
- Particles: no `.scnp` converter exists; rebuild presets by hand or in Reality
  Composer Pro. `burst()`/`restart()` replace warmup pre-simulation.
- Gesture velocity from `DragGesture` arrives in view points; unproject through
  `EntityTargetValue`/camera projection yourself (derived technique, not cited API).
- Choréography concepts (baking, interruption, haptics, sequencing) port from the
  `scenekit-product-stages` skill's recipes - translate mechanisms via the parity
  table, do not copy SceneKit API calls.

## References

- `references/realitykit-parity.md` - the full verified study (every claim checked
  against Apple doc availability data; UNVERIFIED items flagged inline).
- Apple: "Bringing your SceneKit projects to RealityKit" migration article.
- WWDC25 session 288 (SceneKit → RealityKit migration), session 287
  (`MeshInstancesComponent`, tvOS, post-processing), WWDC24 session 10103
  (iOS 18 cross-platform RealityView watershed).
