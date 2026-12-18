# ChanceScale at non-exact ratios (branch w2/ratio)

Files: `csratio.py` (numpy reference, any ratio), `sizes.py` (engine render-size rule, area resize, PSNR), `eval_ratio.py`
(quality at engine sizes), `gen_train.py` + `train_ratio.py` (mixed-ratio / jitter / x2 training), shader
`../../../shaders/chancescale/chancescale_ratio.hlsl` (+ `README_ratio.md`), GPU checks `../test_d3d11_ratio.py`
(used; Direct3D 11 through ctypes + fxc) and `../test_gpu_ratio.py` (wgpu version, NOT run: wgpu was not installed and the
numpy of the user site was half deleted by someone's pip run; numpy was taken read-only from another Python install). Models, frames,
training data are in `samogon-work/models/ratio`, not committed.

## Setup of the quality test

Truth = ColorScene frames 15, 40, 55 (seed 7, HUD on) rendered at 2x the output size and box-averaged by 2 (720p, 1080p,
1440p outputs; 9 frames). Input = exact area (box) average of the truth to the render size from the engine rule
(`render_size`: round to 16, clamp to `out/16`), presets 0.5, 0.58, 2/3. PSNR on RGB 0..255 against the truth at output size,
mean of 3 frames. "x2 model" = the shipped `chancescale_game.npz`; "mixed" = retrained here (below). Scene is synthetic, one
seed: differences under ~0.1 dB mean nothing. Box-downscaled inputs are smoother than a real renderer's (aliased) frames.

## 1. The x2 model does not survive a non-exact ratio

| output, preset | render | ratio x,y | x2 model + new shader | mixed model | Lanczos | cubic |
|---|---|---|---|---|---|---|
| 720p, 0.5 | 640x368 | 2.000 x 1.957 | 27.11 | 35.19 | 34.66 | 34.46 |
| 720p, 0.58 | 736x416 | 1.739 x 1.731 | 23.59 | 36.07 | 35.49 | 35.23 |
| 720p, 2/3 | 848x480 | 1.509 x 1.500 | 19.28 | 36.77 | 36.62 | 36.36 |
| 1080p, 0.5 | 960x544 | 2.000 x 1.985 | 28.75 | 36.68 | 35.98 | 35.78 |
| 1080p, 0.58 | 1120x624 | 1.714 x 1.731 | 25.07 | 37.64 | 36.93 | 36.65 |
| 1080p, 2/3 | 1280x720 | 1.500 x 1.500 | 20.65 | 38.26 | 38.11 | 37.82 |
| 1440p, 0.5 | 1280x720 | 2.000 x 2.000 | 38.12 | 37.87 | 37.17 | 37.00 |
| 1440p, 0.58 | 1488x832 | 1.720 x 1.731 | 26.42 | 38.87 | 38.07 | 37.76 |
| 1440p, 2/3 | 1712x960 | 1.495 x 1.500 | 22.10 | 39.52 | 39.31 | 38.98 |
| (exact x2 for reference) 720p, render 640x360 | | 2.000 | 35.23 | 35.03 | 34.63 | 34.51 |
| (exact x2) 1080p, render 960x540 | | 2.000 | 36.86 | 36.63 | 36.05 | 35.92 |

- With the x2 model, even a 2 percent ratio error (1.957 in y) costs 8 dB and puts it 7 dB under Lanczos. Reason (my reading,
  not isolated further): the filters and the pattern table invert the exact 2x2 box structure; once the true sub-pixel
  offset drifts away from +-0.25 the correction is applied to the wrong phase and overshoots. Phase quantisation to 2x2 is
  therefore fine only for a model that was trained with it.
- Mixed model: +0.15 dB (ratio 1.5) to +0.8 dB (ratio 1.73..2.0) over Lanczos at the same ratio; exact x2 costs 0.2 to 0.25 dB
  against the dedicated x2 model but is still +0.6 over Lanczos.
- Rounding to the 16 grid is harmless for the mixed model: 720p/0.5 renders 640x368 (35.19 dB) versus a hypothetical exact
  640x360 (35.03 dB). More input pixels = better, ratio error itself costs nothing measurable.

## 2. Training variants (320x180 truth, frames 15/40/55, held out: other scene seed than the training frames; mean PSNR)

Training: seed-3 frames (114 frames, 320x180), per frame `reps` random ratios in [1.3, 2.7] (area-resized input), strength
and coherence edges copied from the shipped model, ridge 1, pattern table refitted (every 3rd pair, flips).

| training | R=1.5 | 1.72 | 1.957 | 2.0 | 2.5 |
|---|---|---|---|---|---|
| Lanczos | 31.06 | 30.25 | 29.46 | 29.44 | 28.29 |
| x2 only (retrained here) | 15.58 | 19.12 | 22.16 | 29.88 | 23.39 |
| phase jitter (x2 box with the LR grid shifted by 0, +-1 HR px) | 14.07 | 17.34 | 20.26 | 29.01 | 21.46 |
| mixed ratio, 2 draws/frame | 31.25 | 30.74 | 29.96 | 29.77 | 28.63 |
| mixed ratio, 4 draws/frame (used) | 31.30 | 30.76 | 29.97 | 29.80 | 28.64 |
| mixed, 3x3 phase classes (experiment) | 31.15 | 30.74 | 29.94 | 29.76 | 28.64 |
| mixed, 4x4 phase classes (experiment) | 31.16 | 30.69 | 29.93 | 29.74 | 28.62 |

Phase jitter alone does not help (worse); mixed ratio is what fixes it; finer phase classes do not help (and would
multiply the filter table by 2.25 or 4 and the pattern table too), so the 2x2 classes stay. More draws per frame helps a little.
Not tried: ratios above 2.7 (ultra-performance 3.0), below 1.3 (native/0.77; ratio under ~1.25 should skip the filter), real
aliased renderer frames, more training data (114 frames only), a per-ratio table.

## 3. GPU check (Direct3D 11 + fxc cs_5_0, GTX 1660 shared; cs_5_1 compiles with fxc, but D3D11 CreateComputeShader
rejected the 5_1 blob with E_INVALIDARG, so the run used cs_5_0 of the same source)

| case | result against numpy float64 |
|---|---|
| exact x2, shipped model, frames 15 and 40 | mean diff 0.00014 / 0.00020, and bit-identical to the old `chancescale.hlsl` output (`array_equal` True, same harness) |
| mixed model 640x360 -> 1280x720 | mean 0.00003, PASS |
| 848x480 -> 1280x720 (1.509 x 1.500) | mean 0.00015, max 2.9, PASS |
| 736x416 -> 1280x720 (1.739 x 1.731) | mean 0.00581, 0.23 % pixels > 0.5, PASS |
| 640x368 -> 1280x720 (2.000 x 1.957) | mean 0.00963, max 28, 0.29 % pixels > 0.5, PASS (threshold 0.05) |
| 736x416, InMode 1 (sRGB) | mean 0.00512, PASS |
| shipped x2 model, 640x368 | FAIL by mean 0.094, max 255: the model's weights misbehave on the GPU with a drifting phase (float32 vs float64 flips; not investigated further) |

The inexact differences sit at tie rows: in the 1.957 case 2648 of 2653 differing pixels are on rows where `d` is exactly 0 or
-0.5 (every 45th row), where the float32 and float64 rounding choose different, equally valid phase classes. Not a shader bug.
The last row (x2 model) is a consequence of that model being unstable at these ratios, so the GPU-vs-numpy gap is large there
as well; not an issue for the mixed model.
Speed (D3D11, 640x360 -> 1280x720, wall per frame, 60 frames x 3 runs, GPU shared so only indicative): old 2.05 / 2.05 / 2.09 ms,
ratio shader at x2 2.04 / 1.97 / 2.34 ms, with InMode 1 2.01 / 2.05 / 2.13 ms: no cost visible beyond noise. (Not the wgpu
numbers of the baseline: 1.40 ms there.)

## 4. Recommendation for the engine

1. Keep `render_size` as it is (16 grid, preset scale). With a ratio-trained model nothing is lost by the rounding, so do not
   bend sizes toward an exact x2 (it would also be impossible at 720p/1080p: 640x360, 960x540 are not multiples of 16).
2. Pass the real ratios `RatioX = OutW / InW`, `RatioY = OutH / InH` as float constants; never assume 2.
3. Ship the mixed-ratio model, not the x2 model, whenever the ratio can be inexact (always, except the 1440p/0.5 default).
   Optionally keep the x2 model too and pick it when both ratios are exactly 2.0 (+0.25 dB; costs a second model and 6 MB table).
4. Do not run ChanceScale outside the trained range; suggested: use it for ratio 1.3..2.7 and fall back to the engine's other
   upscaler (or cubic) outside it (native 1.0 and ultra-quality 0.77 need no filter; ultra-performance 1/3 is untested here).
5. For linear-light inputs set `InMode = 1`; for display-referred ones `InMode = 0` (the model was trained on display-referred values).
   The quality effect of InMode 1 was not measured, only its GPU equality with the reference.
6. Larger render size is the lever on quality (ratio 1.5 -> +2 dB over 2.0), not exactness.
