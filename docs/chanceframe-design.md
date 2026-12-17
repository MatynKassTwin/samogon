# ChanceFrame: frame generation from the past only (design)

Status: the HLSL passes and the GPU-versus-numpy gate exist (`shaders/chanceframe/`, `tools/chanceframe/`); nothing
is wired into the engine yet. Reference (private, not in this repository): ChanceLM `framegen/flow.py`
(`predict_pixels`, `HudMask`), `gpu.py` (GLSL port), `reproject.py`, `results/framegen_lab.md`.

## 1. What it does

Given the last two real frames (older P, newer C) and the mouse turn, make the frame half a step AFTER C
(C is at t, the result is for t + T/2). No later real frame is needed, so no frame is held back.

1. Interface (HUD) mask: a pixel that stayed equal (|dLuma| < 3) over frames in which the picture moved is interface
   (score +1 / -2, interface when score >= 6, grown by 2 px). The interface is cut out of P and C (a masked pixel
   takes the nearest free pixel to its left, else right) and put back unmoved from C at the end.
2. Mouse turn taken out: P's brightness is turned by the real camera turn between P and C (`turn`: true
   perspective, then a vertical shift for pitch). What is left is object and walking motion.
3. Motion: coarse-to-fine block search on brightness, 4 levels, block 24 (24, 12, 6, 3 px), full search +-3 at the
   coarsest level, +-1 at the others around the doubled parent vector and the four neighbours' vectors, cost
   = SAD + 0.5 * block * L1 distance from the median of those five bases; sub-pixel by a parabola at the finest level.
4. Per-pixel vector: every pixel picks among 10 candidates (smooth field between block centres, own and 8
   neighbouring blocks' vectors) the one with the smallest 11 x 11 window error.
5. One sampling: the field is read at the place the next turn maps the pixel to, the picture (without interface) is
   bilinearly taken from there minus 0.5 * field; the interface comes from C.

Lab numbers (colour scene, 20 -> 40 fps, mean abs error 0-255): repeat 12.09, this 4.94 (4.85 tuned), interpolation
6.04 (needs the next real frame). Ceiling with a perfect depth warp 3.64.

## 2. What the engine can give at the point where mvfg gets its inputs

`dlssfg::present` takes the inputs recorded at the title's upscaler dispatch (`Inputs`, `dlssfg.rs:827-842`) and
hands mvfg a `Frame` (`mvfg.rs:101-124`, built at `dlssfg.rs:2350-2362`).

| ChanceFrame needs | engine has | where | verdict |
|---|---|---|---|
| picture P, C | `pictures.kept` (copy of the presented texture) and mvfg's own history copy | `dlssfg.rs:2243`, `mvfg.rs:261-270` | have; ChanceFrame needs its own P copy (or use mvfg's `History.picture`) |
| interface-free colour | `hudless::presented(&shown.texture)`: texture before the interface composite, only where the composite is one triangle with known shader hashes | `hudless.rs:15-30,291`, `dlssfg.rs:2126,2305-2345` | replaces steps 1 (mask) completely when present; keep the mask pass as fallback |
| motion vectors | `inputs.copies.vectors`, render size `vectors_size`, scale `vectors_scale`, jitter | `dlssfg.rs:828-842`, `mvfg.hlsl:3-4` (vectors point from newer to older frame, as ours) | replaces steps 3 (search) and 4 (pick) for the 3D part; ours still needed for what the title does not describe (see below) |
| depth | `inputs.copies.depth`, planes, inverted flag | `dlssfg.rs:827-842`, `mvfg.hlsl:54-60` | gives true near/far ordering: could replace the splat order and hole filling, and fixes disocclusion (the ceiling "perfect depth warp" 3.64 vs 4.94) |
| camera matrices | `Camera` (rows right, up, back, position; near/far/fov/aspect) of this and the earlier frame; `View::clip_to_clip_of` | `dlssfg.rs:409-418,1103-1190` | replaces step 2 (turn taken out): the exact reprojection P -> C -> next; the engine does not know the NEXT camera |
| mouse | `RAW_DX/RAW_DY` accumulators fed by `WM_INPUT`; `crate::mousehook::add_motion` | `larp-hle/.../gameinput/mouse.rs:2873-2883`; sensitivity `mouse.rs:2017-2030` | the only source of the camera turn between C and the shown moment; needs a read-and-reset hook (like `set_camera_source`, `dlssfg.rs:421`) and mapping pixels -> radians by the title's sensitivity (learned online, as the lab prototype does) |
| pacing | interval of the last presents, even-pacing grid | `dlssfg.rs:2158-2165`, `pace.rs:1-40` | the half step is `p.interval / 2` |

What the engine data replaces: steps 1 (hudless texture), 3-4 (vectors) and the turn estimate of step 2 (cameras),
leaving ChanceFrame as: reproject C with depth + vectors to the predicted camera (previous camera + mouse extrapolated),
fill holes from the farther side, put the interface back. The numpy block search stays as the fallback for titles
whose vectors/camera are missing (the "no inputs" and "no camera" cases, `dlssfg.rs:2205-2215`), and as the check
that vectors are plausible. Not replaceable: the turn between C and the shown moment (mouse only), and moving
screen-space shading the title's vectors do not describe (mvfg handles it with the "same place in both" rule).

## 3. Latency: past-only prediction versus interpolation

Today (`dlssfg.rs:2436-2449`): the generated frame is shown at once, the title's frame at +step: the generated picture
is BETWEEN the previous real frame and this one, so the real frame C appears T/2 late (for 2x). Added latency T/2
(at 30 real fps: 16.7 ms) plus the generator's own time.

ChanceFrame: show C at once (order of `p.show` and `p.waiting` swapped: `Shown::Kept` now, `Shown::Generated(0)` at
`now + interval / 2`). Latency added: none for C; the generated frame is a forecast of what the player would see
at t + T/2 and costs only its GPU time, which must fit in T/2 (so at 20 real fps 25 ms; measured below).
Price: forecast error (lab: 4.94 vs 6.04 for interpolation, and 12.09 for repeat) and visible mistakes on sudden
motion starts. Mouse look is the dominant case and is handled by the mouse turn, which makes the generated frame
respond to input T/2 earlier than the title's next frame would. Pacing needs the title's present interval; with
variable frame times (`LARP_PACE_FPS` off) the half step is taken from the average interval (`dlssfg.rs:2158-2165`).

## 4. HLSL pass list

All buffers are `RWStructuredBuffer<float>`, one cbuffer, entry points `CS*`; the engine compiles with `cs_5_1`
(checked with fxc, no errors), the test with dxc `cs_6_6 -spirv`.

| pass (file) | in -> out | groups |
|---|---|---|
| CSHud, CSGrow (chanceframe.hlsl) | P, C, score -> mask | 16x16 over the picture |
| CSWithoutPix (fast) / CSWithout | picture, mask -> picture without interface | 16x16 / 64 rows |
| CSLumaHalf (fast) / CSLuma | picture, mask -> brightness (half / full size) | 16x16 over the analysis size |
| CSTurn, CSShiftY | P brightness -> turned (two samplings, as numpy) | 16x16 |
| CSHalf | level -> level / 2 | 16x16 |
| CSSearchWG (fast) / CSSearch | P, C level, parent vectors -> block vectors | one 64-thread group per block / one thread per block |
| CSPickFused (fast) / CSCandErr + CSPick | brightness P, C, block vectors -> per-pixel field | 16x16 tile + 5 px halo, groupshared 26x26 + 26x16 floats / 16x16 |
| CSFinalH (fast) / CSFinal | picture, mask, C, field -> generated frame | 16x16 over the picture |

Memory at 1920x1080 (float buffers): about 8 picture-size buffers x 6 MB plus per-level data: roughly 60 MB;
half the analysis buffers. Engine textures would be `R16G16B16A16_FLOAT`/`R8G8B8A8` instead of float arrays;
the fetch helpers are the only code to change.

## 5. Integration next to mvfg

1. `Generator::ChanceFrame` after `Ditto` in the enum, `ALL`, `name`, `card_name`, `ask_generator` value 6,
   `OFFERED/GAVE_UP/FAILED/GENERATED/SAID` arrays 4 -> 5 (`dlssfg.rs:132-190,2564`, `ask_generator` at
   `dlssfg.rs:290`), `Of::ChanceFrame(chanceframe::Context)` beside `Of::Mvfg` (`dlssfg.rs:1254,1664`).
2. F10: the generator list `Target::FrameGenerator` in `larp-game/src/settings.rs:50,84,418` and
   `larp-hle/src/settings.rs:114,268-274,356,410` gets one more value and a status string (`status.fg_chanceframe_active`, locales).
3. `crates/larp-gpu/src/chanceframe.rs` + `chanceframe.hlsl`/`chanceframe_fast.hlsl`, a copy of the structure of `mvfg.rs`
   (root signature with one constants block and one table; shaders compiled by `crate::host::compile` cs_5_1 at the
   first context). Count of generated frames: 1 (one forecast frame per title frame).
4. Order change in `present`: the swapped show order (section 3) only for this generator.
5. Failure: any error in `generate` returns `Err`; the existing path (`dlssfg.rs:2386-2420`) then presents the
   title's frame as it is and counts it; ChanceFrame additionally repeats the last frame at +T/2 only if
   its own previous output exists. Given up after the usual failures in a row (`gives_up`).
6. Mouse read hook: `set_mouse_source(fn() -> (i32, i32))` that takes and clears the accumulated raw delta
   (`RAW_DX/RAW_DY`), as `set_camera_source`.

## 6. Test plan

* GPU vs numpy (done, `tools/chanceframe/test_gpu.py`): scene frames at 20 fps, half-step frame predicted with the true
  half-step turn; gate mean abs diff < 0.30/255 and the mask within 0.5 % of the pixels. Variants: literal, fast
  (exact), half (quality number).
* Realistic mouse (not run): turn_next = last tick's delta repeated instead of the true one; expect error between
  4.9 and 6.
* Real capture (not run): replay `tools/framegen/replay.py` recordings through the HLSL passes.
* In engine (not done): hudless on/off, no camera, no vectors, resolution change (buffers made again), reset after a scene cut.
* Artifacts to look at: the interface edges, thin lines at fast turns, new areas at the screen edge (mirrored edge
  mode exists in numpy, not ported), doubled objects when the title's vectors are used with a stale camera.

## 7. Measured (GTX 1660, shared with other jobs; median of 3 runs of 5 timed frames, GPU timestamps, indicative)

Quality, 320x180 scene, 5 predicted frames (ticks 30..66), mean abs error vs the true frame: repeat 11.06;
numpy 6.07; literal HLSL 6.09 (GPU-numpy diff 0.077); fast exact HLSL 6.09 (diff 0.077); half-size analysis 6.55
(window 2 at half size; window 5 gave 6.59). The numbers include the start of the path, where motion is large.
The mouse turn used is the true half-step one (oracle); the realistic extrapolated one was not run.

| variant | 320x180 | 1280x720 | 1920x1080 |
|---|---|---|---|
| literal (one thread per block, 10-candidate error buffer) | 5.8 ms | 20.6 ms | 37.2 ms |
| fast, full-size analysis (numpy-exact) | 0.65 | 7.0 | 15.2 |
| fast, analysis at half size (picture sampled at full size) | 0.23 | 2.5 | 5.2 |

Larger sizes use a synthetic pair (noise picture, moved by 2 x 5 px) and 4 + log2(H / 180) pyramid levels; timing
does not depend on the picture. Not measured: full engine integration, real captures, 720p render + upscaler
+ generator in the same frame.
