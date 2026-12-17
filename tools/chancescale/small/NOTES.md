# ChanceScale: smaller and faster models (experiment, branch opt/small)

Files: `variants.py` (numpy reference with patch 7/5/3, angle buckets, hash at output or low resolution),
`exp.py` (train + evaluate one variant), `gen_data.py` (renders the training/held-out frames),
`../../../shaders/chancescale/chancescale_small.hlsl` (HLSL with `-DP_TAPS`, `-DLOWHASH`, `-DBLUR_N`),
`test_gpu_small.py` (GPU harness against `variants.CS`), `bench_all.py` (3 runs per variant).
Model data (.npz) and rendered frames are not committed.

## Method

- Data: `scene_color.ColorScene` + `color_path`, no HUD, rendered at 640x360 and box-averaged to 320x180 (truth);
  input = box downscale to 160x90. Train: scene seed 3, 30/40/60 fps paths, every 6th frame = 434 frames.
  Held-out: scene seed 7 (other textures and path), 20 fps, every 10th frame = 40 frames. PSNR on RGB, input
  downscaled from the truth (same as `scripts/upscale_lab.py`). Ridge 1, 3 strength x 3 coherence buckets.
- Pattern table (LUT) is refitted for every variant on every 3rd training frame (with flips).
- Low-res hash: gradient, 5-tap (or 3-tap) binomial blur and the angle/strength/coherence bucket are computed on
  the 160x90 luma; the 4 output pixels of a 2x2 block share it, phase (4 values) still picks the filter. The filter
  taps still run on the cubic x2 luma. Strength edges are recalibrated on the low-res gradients.
- GPU: low-res hash = 2 extra small passes (CSGradL, CSHashL write one bucket per input pixel); CSApply just reads it.
  GPU result equals the numpy reference of the same variant (mean diff 0.00002 to 0.00006 /255, PASS).

## Quality (held-out, PSNR dB)

Reference points: cubic 32.107, Lanczos-3 32.282. Full model retrained here (7x7, 16 angles, hash at output,
LUT) 33.063; the shipped `chancescale_game.npz` gives 33.074 on the same frames (so training is comparable).

| patch | angles | hash | no LUT | with LUT | taps | filter table | numpy ms, 320x180 out (noisy, CPU was shared) |
|---|---|---|---|---|---|---|---|
| 7x7 | 16 | out | 32.586 | 33.063 | 49 | 110 KB | 88 |
| 7x7 | 16 | low5 | 32.575 | 33.046 | 49 | 110 KB | 54 |
| 7x7 | 8 | out | 32.579 | - | 49 | 55 KB | 87 |
| 7x7 | 8 | low5 | 32.571 | 33.047 | 49 | 55 KB | 60 |
| 7x7 | 8 | low3 | 32.551 | - | 49 | 55 KB | - |
| 5x5 | 16 | out | 32.554 | 33.047 | 25 | 56 KB | 42 |
| 5x5 | 8 | low5 | 32.539 | 33.032 | 25 | 28 KB | 74 |
| 5x5 | 8 | low3 | 32.521 | 33.024 | 25 | 28 KB | 26 |
| 3x3 | 16 | out | 32.525 | 33.034 | 9 | 20 KB | 66 |
| 3x3 | 16 | low5 | 32.518 | 33.026 | 9 | 20 KB | 47 |
| 3x3 | 8 | low5 | 32.509 | 33.020 | 9 | 10 KB | 56 |
| 3x3 | 8 | low3 | 32.496 | 33.016 | 9 | 10 KB | 18 |

(Other grid cells, no LUT, in the same range 32.49 to 32.58; raw lines in `work/results_nolut_grid.jsonl`, not committed.)
Numpy times were taken while other jobs used the CPU: only the order of magnitude means anything.
The LUT adds a 6.1 MB table (5^8 keys x 4 phases floats) to every variant.

Findings:
- All variants stay within 0.05 dB of the full model once the LUT is on (3x3, 8 angles, low-res hash: -0.047 dB).
  Without the LUT they are all within 0.09 dB of each other. Patch size and angle count matter little on this scene.
- The LUT is worth about +0.5 dB for every variant, which is far more than any patch/angle/hash choice. So
  dropping the table is the worst trade: it costs 0.5 dB and saves only about 0.07 ms on the GPU (see below) and
  6 MB. The 7x7 filter itself is not the quality source on this data.
- Caveats: one held-out scene seed, 40 frames, synthetic scene; a single training pass. Differences of 0.01 to
  0.02 dB are inside what a different seed would change. The ranking of the small variants among themselves is
  not established; the gap to Lanczos (+0.73 dB with LUT) is.

## Speed on the GPU (NVIDIA GTX 1660, Vulkan, 640x360 -> 1280x720, GPU timestamps, 100 frames x 3 runs, median)

The GPU was shared with other agents: numbers are indicative (individual runs vary by up to 25 percent).

| variant | PSNR dB | taps | GPU ms (median of 3) | passes (ms, one run) |
|---|---|---|---|---|
| 7x7, 16 angles, hash at output, LUT (current) | 33.063 | 49 | 1.51 | Base 0.18, Grad 0.13, Apply 1.39 |
| 7x7, 16 angles, hash at output, no LUT | 32.586 | 49 | 1.45 | Apply 1.12 |
| 7x7, 8 angles, low5 hash, no LUT | 32.571 | 49 | 0.92 | Base 0.18, GradL 0.04, HashL 0.07, Apply 0.50 |
| 7x7, 8 angles, low5 hash, LUT | 33.047 | 49 | 0.90 | Apply 0.55 to 0.73 |
| 5x5, 16 angles, hash at output, no LUT | 32.554 | 25 | 0.99 | Base 0.18, Grad 0.16, Apply 0.64 |
| 5x5, 8 angles, low3 hash, no LUT | 32.521 | 25 | 0.65 | Base 0.23, GradL 0.04, HashL 0.04, Apply 0.35 |
| 5x5, 8 angles, low3 hash, LUT | 33.024 | 25 | 0.73 | Apply 0.42 |
| 3x3, 16 angles, hash at output, no LUT | 32.525 | 9 | 0.76 | Base 0.19, Grad 0.13, Apply 0.42 |
| 3x3, 8 angles, low3 hash, no LUT | 32.496 | 9 | 0.48 | Base 0.23, GradL 0.04, HashL 0.04, Apply 0.20 |
| **3x3, 8 angles, low3 hash, LUT** | **33.016** | 9 | **0.49** | Base 0.18, GradL 0.04, HashL 0.03, Apply 0.24 |
| 3x3, 8 angles, low5 hash, LUT | 33.020 | 9 | 0.62 | HashL 0.07 (5-tap blur costs more than the 3-tap) |

Picks (quality/time):
1. **Fast: 3x3, 8 angles, low-res hash with 3-tap blur, LUT kept**: 0.49 ms against 1.51 ms (3.1x faster), -0.047 dB
   against the current model, still +0.73 dB over Lanczos. Filter table 10 KB.
2. **Near-lossless: 7x7, 8 angles, low-res hash (5-tap blur), LUT kept**: 0.90 ms (1.7x faster), -0.016 dB. The gain here
   is only the low-res hash (and 8 angles); the 7x7 patch is kept. 5x5 low3 + LUT (0.73 ms, 33.024) sits between them
   and is not a better point than either.

The hash at output resolution (5x5 blur of 3 floats per pixel, 75 loads) is about as expensive as the 7x7 filter itself:
moving the hash to low resolution saves about 0.5 ms at 720p output; going 7x7 -> 3x3 saves another 0.4 ms.
After this, CSBase (0.18 to 0.23 ms) is 40 percent of the 3x3 variant: the next target (fuse CSBase into CSApply, which the
`fuse` branch is looking at).

## Reproduce

    PYTHONPATH=<ChanceLM>/src;tools/chancescale/small python -P tools/chancescale/small/exp.py --patch 3 --angles 8 --hash low --blur 3 --lut 1 --save m.npz
    python tools/chancescale/small/test_gpu_small.py --chancelm <ChanceLM>/src --model m.npz --dxc dxc.exe --patch 3 --hash low --blur 3 --bench 100
(run `exp.py` from a folder holding `gen/tr30.npz, tr40.npz, tr60.npz, te.npz` made with `gen_data.py`; use `python -P`
when a folder named `chancelm` is in the working directory.)
