# Baselines: bicubic, Lanczos-3, FSR 1 vs ChanceScale

All numbers are from this machine (GTX 1660, shared with other jobs, so timings are indicative: median of 3 runs
of 60 frames each, GPU timestamps). Run:

    python tools/baselines/make_frames.py --chancelm <ChanceLM>/src --out <work>            # 6 frames, 320x180 truth
    python tools/baselines/make_frames.py --chancelm <ChanceLM>/src --out <work> --hd        # 1920x1080 truth (slow)
    python tools/baselines/eval.py --chancelm <ChanceLM>/src --model <chancescale_game.npz> --dxc <dxc> --work <work> --track sm|hd
    python tools/baselines/bench.py  --chancelm ... --model ... --dxc ...
    python tools/baselines/rcas_sweep.py <work> <ChanceLM>/src
    python tools/baselines/make_figure.py <work> shaders/baselines/compare.png

Shaders: `baselines.hlsl` (BicubicUp, Lanczos3Up, Lanczos3H/V separable, FsrEasu, FsrRcas). FSR 1 source: see SOURCES.md
(real AMD code, not a reimplementation). FSR runs in sRGB (display-referred) space as ChanceScale does; RCAS sharpness 0.2 stops.

## Quality (mean of 6 frames of the ChanceLM colour scene, frames 5,15,...,55; PSNR on RGB, SSIM on luma, window 7)

Track A: 160x90 -> 320x180 (x2, truth = 2x supersampled render). Track B: 1280x720 -> 1920x1080 (x1.5; ChanceScale = x2 then Lanczos downscale).

| method | A PSNR dB | A SSIM | B PSNR dB | B SSIM |
|---|---|---|---|---|
| bicubic | 29.08 | 0.8258 | 37.79 | 0.9678 |
| Lanczos-3 | 29.16 | 0.8298 | 37.92 | 0.9688 |
| FSR 1 EASU only | 29.08 | 0.8228 | 37.90 | 0.9679 |
| FSR 1 EASU+RCAS (0.2) | 28.81 | 0.8346 | 36.14 | 0.9556 |
| ChanceScale | **29.74** | **0.8495** | **38.78** | **0.9754** |

RCAS sharpness sweep on track A (stops; smaller = sharper): 0.0 -> 28.11 / 0.8201, 0.2 -> 28.81 / 0.8346, 0.5 -> 29.09 / **0.8368**,
1.0 -> **29.17** / 0.8334, 2.0 -> 29.13 / 0.8277, off -> 29.06 / 0.8225. Even the best FSR setting stays below ChanceScale
(29.17 vs 29.74 dB, 0.837 vs 0.850 SSIM). Per frame, ChanceScale beat every baseline on every one of the 12 frames in both
PSNR and SSIM (SSIM: FSR 1 at 0.2 is the strongest baseline on frame 45 of track A at 0.874 vs 0.892, still lower).

Picture: `compare.png` (zoomed crop where bicubic is worst; top row track A, bottom row track B).

## Speed (GPU ms per frame, median of 3, shared GPU)

| output | bicubic | Lanczos-3 | Lanczos-3 separable | EASU | FSR 1 (EASU+RCAS) | ChanceScale x2 |
|---|---|---|---|---|---|---|
| 1280x720 from 640x360 (x2) | 0.23 | 0.53 | 0.20 | 0.14 | 0.37 | 2.53 (noisy; idle baseline 1.40) |
| 1920x1080 from 960x540 (x2) | 0.39 | 0.96 | 0.48 | 0.34 | 0.71 | 3.20 (idle baseline 3.29) |
| 1920x1080 from 1280x720 (x1.5) | 0.39 | 0.89 | 0.64 | 0.31 | 0.79 | see below |

ChanceScale has no x1.5 mode. The route used in Track B (x2 on 1280x720 -> 2560x1440, then downscale) costs
CSBase 0.72-0.78 + CSGrad 0.52-0.59 + CSApply 4.7-5.0 = about 6.2 ms (median of 3: 6.18) plus an unmeasured downscale pass.
FSR 1 EASU has 4 gathers and is the cheapest; the gather emulation here (4 Loads, rgba32float input) is a little slower than a
real hardware gather would be, so real FSR timings are not worse than these.

## Where ChanceScale wins and loses against FSR 1

- Wins on quality in this test: +0.6 dB over the best baseline (Lanczos) at x2, +0.9 dB over Lanczos/EASU at x1.5; +0.58 dB over the
  best RCAS setting. SSIM is also highest. EASU alone is no better than bicubic on this scene in PSNR (this is a synthetic
  game-like scene, flat colours with hard 1-pixel edges; FSR is tuned for real game content, so do not generalise).
- RCAS raises SSIM at x2 (sharper edges) but lowers PSNR, and at 1080p it lowers both (0.9556 vs 0.9679): it adds ringing on
  the grass texture. See the bottom row of compare.png.
- Loses on speed by a large margin: ChanceScale is about 4.5x slower than FSR 1 at 1080p x2 (3.2 vs 0.71 ms) and about 8x
  slower than FSR 1 at x1.5 (6.2 + downscale vs 0.79 ms). On a GTX 1660 FSR 1 fits in 0.4-0.8 ms; ChanceScale spends 3.2 ms
  at 1080p x2 (CSApply is ~80 percent).
- Loses on flexibility: ChanceScale is x2 only; FSR 1 and Lanczos take any ratio.
- Limits of this evidence: one synthetic scene (ChanceLM's own scene, the model was trained on that kind of scene, so ChanceScale
  is favoured), the low-res input is a box downscale (not a real render), 6 frames, no real game footage, timings on a shared GPU.
