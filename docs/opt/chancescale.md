# ChanceScale (fast model) quality pass, branch opt2/scale

Model: models/ratiofast/m_r13_2.7.npz (FAST, shader chancescale_fast_ratio.hlsl). All numbers below are measured here.
Eval: tools/chancescale/opt/evalq.py (numpy reference, fp16 filters, PSNR on RGB, SSIM = 7x7 box window on luma, own implementation).
Data: engine frames 15/40/55 (truth 720p/1080p, input = area average) in 5 render->output configs, plus held-out 320x180 frames at ratios 1.5/2/3.

## Baseline (before)
| set | model PSNR/SSIM | Lanczos | bicubic |
|---|---|---|---|
| mean of 5 engine configs | 36.179 / 0.9505 | 35.4 (see table in fastratio/NOTES.md) | - |
| mean of all 14 configs | 34.274 / 0.9161 | 33.833 / 0.9026 | 33.610 / 0.8984 |

## Levers tried (engine mean of 5 configs, PSNR dB; baseline 36.179)
| lever | PSNR | note |
|---|---|---|
| clamp luma to min..max of 3x3 input neighbourhood (margin 0) | 36.518 | best simple one, +0.34 |
| same, margin 1 / 2 / 4 / 8 | 36.497 / 36.455 / 36.362 / 36.243 | tighter is better |
| LUT gain 1.3 / 1.6 | 36.015 / 35.758 | worse |
| LUT gain 0.7 (alone) | 36.240 | +0.06; no gain once clamp is on |
| chroma cubic a = -0.75 / -1.0 | 36.212 / 36.214 | +0.03, cheap, not done |
| chroma unsharp (3x3 blur, gain 1.0) | 36.354 | +0.17 alone, +0.12 on top of clamp; needs output-res chroma blur, expensive, not done |
Ringing at edges was the biggest lever. Texture tail / ratio-specific behaviour not explored beyond these (not measured). No retraining done.

## Implemented: neighbourhood clamp (shader define CS_NBCLAMP, default 1)
Luma after table + LUT is clamped to min..max of the 3x3 input luma around the nearest input pixel (already in the groupshared tile).
Numpy reference: FR.upscale_r(..., nbclamp=True). Table/model files unchanged (no re-export).

After (numpy fp16, no-clamp -> clamp), PSNR/SSIM:
| config | before | after |
|---|---|---|
| held-out R1.5 | 35.498 / 0.9497 | 36.015 / 0.9494 |
| held-out R2.0 | 33.672 / 0.9153 | 33.892 / 0.9156 |
| held-out R3.0 | 30.792 / 0.8317 | 30.817 / 0.8304 |
| 640x368 -> 1280x720 | 35.206 / 0.9421 | 35.318 / 0.9411 |
| 848x480 -> 1280x720 | 36.832 / 0.9653 | 37.391 / 0.9664 |
| 960x544 -> 1920x1080 | 36.678 / 0.9575 | 36.837 / 0.9576 |
| 1280x720 -> 1920x1080 | 38.259 / 0.9742 | 39.090 / 0.9767 |
| 640x368 -> 1920x1080 | 33.923 / 0.9132 | 33.955 / 0.9132 |
| mean of 14 | 34.274 / 0.9161 | 34.556 / 0.9159 |
PSNR rises on every config (+0.03 to +0.83 dB). SSIM is flat on average (+0.0025 at best, -0.0013 at worst: 3.0 ratio held-out and 640x368 -> 720p slightly lower).
Over Lanczos mean of 14: +0.441 -> +0.723 dB.

## GPU gate and speed (GTX 1660, Vulkan via dxc + wgpu, test_gpu_fastratio.py, frame 40)
vs numpy (with clamp): 640x368 -> 1280x720 mean abs diff 0.0086/255 (tie rows only, as before), 1280x720 -> 1920x1080 mean 0.00009/255; PASS.
GPU vs truth: 36.059 -> 36.145 dB (720p), 38.867 -> 39.502 dB (1080p).
Rust: cargo check/test -p larp-gpu chancescale (32 passed, shader compiles at cs_5_1); D3D12 test chancescale_fast_matches_reference against the new reference:
mean 0.00016 / 0.00024 / 0.0146 of 255 (x2 / inexact / 1.95), PASS.
GPU timestamps, median of 100 frames, 3 runs (clamp off -> on):
| output | off | on | change |
|---|---|---|---|
| 1280x720 | 0.387 ms | 0.408 ms | +5.5 % |
| 1920x1080 | 0.854 / 0.854 / 0.764 | 0.888 / 0.880 / 0.737 | about +3 % (one noisy run), GPU shared |

## Not verified
Real game frames, other GPUs, in_mode 1 with the clamp on the D3D12 path, the ssim implementation against a reference library.
