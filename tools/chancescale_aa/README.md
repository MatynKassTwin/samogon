# ChanceScale: anti-aliasing model, input colour space, thin lines

Branch `opt/aa`. The shader is unchanged; only the model tables differ. All numbers: PSNR in dB, mean over 40 held-out
frames (ChanceLM colour scene, seed 7, every 10th frame of a 20 s walk), aliased 160x90 input, 2x2-supersampled 320x180
truth. GPU timings are indicative (shared GTX 1660, median of 3 runs).

Reproduce (needs the private ChanceLM checkout copied to `work/chancelm`, scripts run from `work/`):
`gen_data.py` (renders train/test frames, about 30 s on 11 cores), `run_aa.py`, `train_variants.py`, `exp_color.py`,
`gen_lin.py` + `exp_lin2.py`, `exp_lines.py`. Raw numbers are in `results/*.json`. Models and data are not committed.

## 1. Upscale + anti-alias in one step

Data files were missing; `gen_data.py` re-renders the same path/scene/frames as `scripts/framegen_cache.py` (train
`color_30_s3` every 3rd frame = 200 frames, test `color_20_s7` every 10th = 40 frames). Frames are stored as uint8.

| method | dB |
|---|---|
| Lanczos-3 of the aliased input | 27.88 |
| shipped game model (trained on box-downscaled input), given aliased input | 26.94 |
| ChanceScale-AA, filters only | 29.01 |
| **ChanceScale-AA, filters + table** | **29.03** |
| (reference) Lanczos if the input were already smooth | 31.96 |

The lab numbers (29.03 against 27.87) reproduce. The model was exported with a copy of `export_model.py`
(47040 filter floats, 1562500 table floats, 6.4 MB) and run through the GPU harness: mean difference to the numpy
reference 0.0013 to 0.014 out of 255 on four held-out aliased frames (PASS; up to 0.8 % of pixels differ by more than 0.5
because of bucket-edge flips in float32), and 0.00006 on the synthetic 640x360 image. GPU PSNR on four held-out
frames (0, 12, 25, 38): 27.30 dB, numpy 27.31 dB, Lanczos 26.37 dB (+0.93 dB; this subset is harder than the 40-frame mean).

Speed (640x360 -> 1280x720, GPU time, 3 runs): AA model 1.464 / 1.489 / 1.476 ms (median 1.476), shipped game model
1.488 / 1.445 / 1.538 ms (median 1.488). No difference, as expected.

## 2. Input colour space and exposure

All in display space against the display-averaged truth.

Linear-light input (input decoded with the sRGB curve, output compared after sRGB encode):

| variant | dB |
|---|---|
| AA model on normal display input (reference) | 29.03 |
| Lanczos on display values | 27.88 |
| Lanczos on linear values | 27.23 |
| AA model fed linear directly | 27.79 (-1.24 dB, loses all of its gain over Lanczos-on-display) |
| game (box) model fed linear directly | 25.86 |
| **AA model, sRGB encode before, decode after** | **29.03** (identical, it is the same model on the same values) |
| AA model, sqrt encode / square decode (gamma 2.0, cheap) | 28.97 (-0.06) |
| model retrained on linear data, fed linear | 27.91 |

Also with a truth supersampled in linear light (decode each sample, average, encode; `exp_lin2.py`): Lanczos in
linear 27.25, AA with sRGB wrap 28.95, AA retrained on the linear-averaged truth with sRGB wrap 28.97, AA retrained in
linear domain 28.04. The domain of the supersampling average does not matter; the domain the filters see does.

Exposure (+-20 percent, applied in linear light then encoded; display gain gave the same picture):

| exposure | Lanczos | AA | AA trained with exposure jitter | AA + oracle gain | AA + auto gain (mean luma) |
|---|---|---|---|---|---|
| x0.8 (linear light) | 28.68 | 29.83 | 29.82 | 29.84 | 29.67 |
| x1.2 (linear light) | 27.26 | 28.40 | 28.39 | 28.40 | 28.29 |
| x0.5 / x1.5 | 30.39 / 26.55 | 31.52 / 27.68 | 31.51 / 27.66 | 31.55 / 27.67 | 31.33 / 27.61 |
| x0.8 / x1.2 (display gain) | 29.81 / 26.44 | 30.95 / 27.57 | 30.93 / 27.55 | 30.97 / 27.56 | 30.81 / 27.49 |

Exposure does not break the model: the gain over Lanczos stays +1.1 dB at x0.5 to x1.5. Exposure-jitter training, an
oracle gain and a mean-luma auto gain bring nothing (auto gain even costs 0.15 dB because scene brightness varies
frame to frame). Absolute PSNR moves with exposure for every method (it is a property of the truth, not the filter).

Proposed preprocessing, no table change: in `CSBase` (once per low-res texel) convert the input to display-referred
before the YCbCr conversion; in `CSApply` convert back if the target is linear. sRGB piecewise or `pow` is exact; the
sqrt / square pair is nearly free in ALU and costs 0.06 dB. If the engine hands over tone-mapped (display-referred)
colour, nothing is needed, which is the current `InScale` contract.

## 3. Thin lines and HUD-like patterns

Pattern on the low-res grid (160x90), truth = pixel-doubled (a 1-pixel line is exactly 2 output pixels); fg 200, bg 60,
so nothing clips. "over" = max output minus 200, "under" = 60 minus min output (halo), in 0..255 units, contrast is 140;
a value pinned at 55 or 60 means clipping at 255 or 0 (worse than shown). Cross-section of a single bright 1-pixel line
(the 8 middle output columns, truth `60 60 200 200 60 60`):

| method | profile | peak | over | under |
|---|---|---|---|---|
| Lanczos-3 | 50.5 41.3 97.9 185.0 185.0 97.9 41.3 50.5 | 185 | 36.8 | 42.8 on dense lines, 18.7 at the line |
| cubic | 56.7 50.2 91.7 181.4 181.4 91.7 50.2 56.7 | 181 | 22.4 | 22.4 |
| shipped game model | 53.2 35.3 81.4 200.8 199.4 81.5 36.2 53.3 | 200 | 52.6 (clips) | 60.0 (clips) |
| **AA model** | 59.6 54.4 98.0 165.7 162.8 95.5 55.4 57.9 | 165 | 8.8 | 19.3 |

Bright-on-dark text-like glyphs (5x7, 1-pixel strokes): Lanczos over/under 43.4/48.7, cubic 24.5/23.9, game model
55/60 (clipped), AA 7.4/11.3. Dark-on-bright text: Lanczos 48.7/43.4, cubic 23.9/24.5, game 55/60, AA 14.7/6.3.
Ringing far from edges (RMS error at least 3 px from any edge): Lanczos 1.2 to 1.5, game 1.0 to 1.7, cubic 0.4,
AA 0.5 to 0.7. PSNR against the pixel-doubled truth: cubic 30.0, game model 29.8 to 31.5, Lanczos 28.5 to 28.7,
AA 26.3 to 27.2.

So the AA model has the least overshoot and halo of the sharp filters, but it is a smoothing model: it dims and widens
thin bright features (the line peak keeps 71 percent of its contrast, Lanczos 89 percent, the game model 100 percent)
and has the lowest PSNR on pixel-exact content. The shipped game model overshoots by 50 to 60 levels on 1-pixel lines
(clipping at 255 and at 0). A 1-hi-res-pixel line in a box-downscaled input keeps only 112 of 200 in the AA model
(Lanczos 122, game 130). Pasted into held-out frames the findings are the same (region PSNR: game 31.0, cubic 28.9,
Lanczos 27.6, AA 25.6).

## Recommendation

- Ship the AA model (`upscale_aa.npz`, trained on aliased input) for the 3D scene: +1.15 dB over Lanczos on the
  aliased render it is meant for, the same speed as the shipped model, with much less overshoot. Do not feed it
  box-filtered or already anti-aliased input (the box-trained model is better there: 29.26 versus 28.59 on photos);
  with TAA or MSAA input the AA model has not been measured here and should not be assumed to help.
- Keep the box-trained game model only if the input is already smooth or if exactness of fixed 1-pixel details
  matters more than overshoot. Its 1-pixel-line behaviour is the worst (clipping halos), so it should not touch a HUD.
- Draw the HUD and text after the upscale at native resolution. If the HUD is in the low-res target, neither model is
  good for it; the AA model blurs strokes (71 percent contrast), the game model rings.
- Colour: keep the display-referred contract. If the engine ever supplies linear light, add sRGB (or sqrt/square)
  encode in `CSBase` and the inverse after `CSApply`; feeding linear directly costs 1.24 dB. No exposure handling
  is needed. No retraining for exposure or linear light is justified by these numbers.

## Limits

One synthetic scene (aliased point samples of a software raycaster), 40 frames from one seed, PSNR only, no
perceptual metric, no temporal stability, no real game footage. The line/text tests use hand-made patterns.
Training set is the lab's: 200 frames of the same scene family.
