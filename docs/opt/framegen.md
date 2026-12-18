# ChanceFrame: measured failure modes and two improvements (branch opt2/frame)

Past-only prediction cannot be perfect: the frame at t + T/2 depends on what happens after C (a new object, a mouse
turn not yet made, a thing that starts to move). The goal here is a lower measured error and fewer visible artifacts,
nothing more. Everything below was measured on the synthetic colour scene (320x180, 20 -> 40 fps, predicting the
tick between two real frames); nothing was measured on real game captures (none were available in this checkout:
`recipes/frames` holds stills for the upscaler, not sequences).

## Method

`tools/chanceframe/eval_frame.py`: for every real frame pair (P = tick i-2, C = tick i) predict tick i+1, from tick 6
on (the interface mask needs a few frames; the start of the run is counted in the HLSL gate, not here). Error against
the true frame: mean abs error 0-255 (MAE), PSNR, SSIM (7x7 box, luma). Also MAE inside the interface, on the 10 %
strongest edges and in the 10 % of pixels that changed most between P and C. Baselines: repeat C; blend 0.5 (P + C)
(blending two past frames: worse than repeating). Mouse turn for the half step: "real" = the last tick's turn repeated
(what the engine can know); "oracle" = the true next turn. Sequences: `scene_s3` (the one in the repo notes) and four
more made with `make_scene.py` seeds 1, 2, 4, 5, 70 ticks each (35 predicted frames per scene minus the warm-up).

## Failure modes found (baseline, "real" turn, all five sequences)

| mode | evidence |
|---|---|
| Interface (HUD) not recognised | MAE inside the interface 11.6 (repeating C gives 2.9). The mask was learnt only when the mouse turn between P and C was >= 2 px; on `scene_s3` it was empty until tick 64 of 70 (recall 0 %), so the interface was warped with the world (error 15-20 on those pixels for 30 frames). When it did fire its precision was 38 %: flat world areas passed as interface (tolerance 3). |
| Edges of moving things | MAE on strong edges 16.0 (flat areas 3-4): the vector was read where the thing WAS in C, not where it will be, so the edge is shifted by half a step of its own motion. |
| Fast turn | MAE 6.83 in the faster half of the ticks versus 5.41 in the slower half. |
| Not addressed | New areas at the screen edge, disocclusion behind moving things, thin lines at fast turns: still the largest part of the remaining error (edges 13.5 after versus 3-4 in flat areas). A shrink-toward-C by match confidence was tried and made things much worse (MAE 10.6), dropped. |

## Improvements (numpy reference `tools/chanceframe/improve.py`, then HLSL, GPU-vs-numpy gate)

1. **Interface mask from the picture (`hud2`)**: the picture counts as "moved" when at least 10 % of every 4th pixel
   (in x and y) changed by the tolerance or more; tolerance 3 -> 1.5. New passes `CSMoved` (one 256-thread group
   reduction) and `CSHud2`. The tolerance 1.5 is tuned on this scene (1.0 was slightly better still, 2.0 and 3.0
   worse); the scene's interface is pixel-exact, so a real title with a noisy composite may need a larger value.
2. **Vector read where the thing will be (`iter2`)**: `q = t - 0.5 * field(q)`, twice, in `CSFinal` / `CSFinalH`
   (constant `ITER`; 1 gives the old behaviour).

Constants: `cf_pipeline.py` (`HUD_TOL, ITERS, MOVED_STRIDE, MOVED_FRAC`). The cbuffer grew from 80 to 96 bytes
(`ITER, STRIDE, FRAC`, pad); `--legacy` in `test_gpu.py` and `improved=False` in the pipelines keep the old passes.

## Result: error before -> after (numpy reference, "real" turn)

| sequence | repeat C | blend | before MAE / PSNR / SSIM | after MAE / PSNR / SSIM |
|---|---|---|---|---|
| scene_s3 | 12.99 | 14.40 | 5.455 / 23.50 / 0.869 | 4.299 / 27.94 / 0.895 |
| seed 1 | 8.22 | 9.64 | 4.438 / 27.40 / 0.847 | 4.449 / 27.36 / 0.840 |
| seed 2 | 21.77 | 27.02 | 9.409 / 20.73 / 0.785 | 9.102 / 20.93 / 0.797 |
| seed 4 | 7.29 | 8.87 | 4.226 / 26.27 / 0.873 | 3.664 / 29.29 / 0.882 |
| seed 5 | 13.13 | 16.46 | 7.063 / 25.18 / 0.799 | 6.833 / 25.43 / 0.804 |
| **mean of the five** | 12.68 | 15.28 | **6.118 / 24.62 / 0.8345** | **5.669 / 26.19 / 0.8435** |

Interface MAE 11.6 -> 6.8; strong-edge MAE 16.0 -> 13.5. Each part alone (mean): `hud2` 5.787 / 26.04 / 0.8407,
`iter2` 6.004 / 24.74 / 0.8371. With the oracle turn: 6.010 -> 5.546 MAE, PSNR 24.67 -> 26.26. Not better everywhere:
seed 1 is unchanged (+0.01) with SSIM -0.006, and on seed 2 the interface error got worse (12.95 -> 14.80) although
the whole frame improved a little. The gains are concentrated where the baseline lost the interface (scene_s3, seed 4).

## GPU versus numpy (GTX 1660, dxc cs_6_6 spirv, scene_s3, 5 predicted frames)

* literal and fast (exact): mean abs difference GPU - numpy 0.0177 (gate 0.30), mask pixels differing 0, PASS.
  Error against the true frame: GPU 4.923, numpy 4.925, repeat 11.059.
* half-size analysis: PASS on its own gate (GPU 5.237 versus numpy 4.925; the half variant is not numpy-exact).

Known limits (review of this branch):

* On seed 2 (scene_s2) the fast variant (1.239 re-measured; reviewer saw the same for literal) does NOT pass the 0.30 gate: GPU - numpy 1.239, up to 2.9 at ticks 40 and 50.
  The legacy path also fails there (fast legacy 1.009), so this is not a regression of this branch; likely float divergence
  of the search on a hard scene. Error against truth is still fine (GPU 10.67, numpy 10.76, repeat 22.2). The "gate passes"
  statement above holds for scene_s3 and scene_s4 only.
* `improved=True` is now the default in Literal/Fast and the cbuffer grew from 80 to 96 bytes (CB_SIZE == 96). Tools and
  shaders only; the engine integration must adopt the layout and the default deliberately.
* HUD_TOL=1.5 and FRAC=0.10 were tuned on synthetic scenes with pixel-exact interface; noise or dithering in a real composite
  may make the world look like interface and switch CSMoved off. Not measured on real footage.

## Cost at 1280x720 (GPU timestamps, summed over passes; GTX 1660 shared with other jobs, 3 alternating runs each)

| variant | before (legacy passes) | after |
|---|---|---|
| half-size analysis | 2.17 - 2.38 ms | 2.27 - 2.40 ms |
| fast, full-size analysis | 6.19 - 6.34 ms | 6.34 - 6.91 ms |

The added cost is about 0.1 - 0.3 ms, inside the run-to-run noise; the one-time cost of CSMoved at 720p is 0.12 - 0.43 ms
in single runs. 1080p numbers from the same machine were noisy (another process used the card) and are not quoted.

## Not verified

Real captures; the engine integration; whether tolerance 1.5 holds on a title whose interface composite has noise;
the realistic mouse for the interface-less ticks beyond "last turn repeated"; disocclusion and screen-edge revealing
(still open: mirror edge mode exists in numpy and is not ported).
