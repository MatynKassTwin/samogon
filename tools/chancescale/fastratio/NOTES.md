# ChanceScale FAST-RATIO (branch w3/ratiofast)

Combines w2/ratio (any ratio, nearest-pixel 2x2 phase, mixed-ratio training) with w2/v2fast (small 3x3 model, fused groupshared
pass, half table in a constant buffer). Shader `shaders/chancescale/chancescale_fast_ratio.hlsl` (entry `CSFR`, ONE pass),
numpy reference `frmodel.py` (class FR), trainer `train_fr.py`, evaluation `eval_fr.py`, GPU test `../test_gpu_fastratio.py`
(wgpu/Vulkan), x2-versus-v2fast test `../test_x2_vs_v2fast.py`, exporter `../export_fast_ratio.py` (also
`export_model.py --format fast_ratio`; default behaviour of export_model.py unchanged). File layout: header of export_fast_ratio.py.
Models (not in git): `samogon-work/models/ratiofast/` (`m_r13_2.7.npz` = chosen, `m_r13_3.3.npz`, `.csm`, logs).

Design: one thread per OUTPUT pixel, 16x16 tile; groupshared 20x20 input halo (Y, Cb, Cr), per column/row cubic weights, 18x18 gradient
products, 16x16 bucket tile (hash at input resolution, 3-tap blur), separable cubic luma (HL, CL), cubic chroma from the tile.
Table: constant buffer, 2 uint4 per (bucket, phase) (half packed), 9 KB. Pattern table: float buffer, key*4+phase.
Supported ratio >= ~1.2 (tile limits; numpy equality checked at 1.24); skip the filter below that. Border behaviour as the reference.

## Training (data of w2/v2fast: seed 3, 434 frames 320x180; held-out: seed 7, 40 frames te.npz, other times than training)
Per frame 4 random ratios R in [lo, hi], input = exact area average (1736 pairs), strength edges = terciles of the LR gradient pooled
over the draws, ridge 1, table: every 3rd pair with flips, shrink 60. Training 1.5-3 min each.

## PSNR (numpy float64; 10 held-out frames, mean; Lanczos at the same ratio) [1.3-2.7 | 1.3-3.3 | Lanczos]
| ratio | 1.3-2.7 | 1.3-3.3 | Lanczos |
|---|---|---|---|
| 1.33 | 36.387 | 35.994 | 36.300 |
| 1.5 | 35.499 | 35.229 | 35.124 |
| 1.7 | 34.717 | 34.603 | 33.973 |
| 1.985 | 33.501 | 33.470 | 32.876 |
| 2.0 | 33.673 | 33.542 | 33.020 |
| 2.5 | 31.950 | 31.967 | 31.444 |
| 3.0 | 30.792 | 30.824 | 30.410 |
Engine sizes (frames 15/40/55 with HUD, truth from models/ratio, input = area average to the render size):
| render -> output | 1.3-2.7 | 1.3-3.3 | Lanczos |
|---|---|---|---|
| 640x368 -> 1280x720 | 35.207 | 35.134 | 34.662 |
| 848x480 -> 1280x720 | 36.834 | 36.548 | 36.617 |
| 960x544 -> 1920x1080 | 36.680 | 36.612 | 35.984 |
| 1280x720 -> 1920x1080 | 38.262 | 37.939 | 38.111 |
| 640x368 -> 1920x1080 (1/3) | 33.924 | 33.946 | 33.609 |
Decision: 1.3-2.7. The 1.3-3.3 model wins only 0.02-0.03 dB at 3.0 and loses 0.1-0.4 dB at 1.33-1.7 (below Lanczos at 1.33/1.5-ish
inputs). The 2.7 model still beats Lanczos at 3.0 (+0.38 held-out, +0.31 at 640x368 -> 1080p), so ultra-performance is covered.
Ratio 1.33 only +0.09 over Lanczos, 1.5 at 1280x720 -> 1080p +0.15: little gain near 1.3-1.5, as in the ratio branch.
Not compared with the big 7x7 ratio model on the same frames here (earlier ratio-branch numbers: 960x544 -> 1080p mixed 7x7 36.68 vs 36.680 here, i.e. equal).

## GPU check (GTX 1660, Vulkan via dxc + wgpu, vs numpy with fp16-rounded filters)
exact x2 160x90: mean 0.00002, max 0.000; 848x480->1280x720 mean 0.0001; 640x368->1920x1080 (3.0) mean 0.00007; 161x90->200x113 (1.24) mean 0.00004;
170x100->333x250 mean 0.00003; the two cases with a 1.957/1.73 y ratio: mean 0.002, max 22-45 on tie rows only (<0.1 % of pixels > 0.5; float32 vs float64 pick
the other equally valid phase class, as documented in ratio/NOTES.md); 736x416 with InMode 1 mean 0.0019. All PASS (< 0.05).
Exact x2 against chancescale_v2fast.hlsl (same model, same table, FT=3): mean abs diff 0.000001 and 0.000000 /255, max 0.0000 (not bit-equal, float rounding of operation order).
fxc -T cs_5_1 compiles (no errors); dxc -spirv OK. Not run: D3D12 execution of cs_5_1, real game frames, hash/phase at ratio < 1.2.

## Speed (GPU timestamps, median of 50 frames, 3 runs; GPU shared, so indicative; noise was below 1 %)
| input -> output | ms |
|---|---|
| 640x360 -> 1280x720 | 0.384 |
| 848x480 -> 1280x720 | 0.385 |
| 960x540 -> 1920x1080 | 0.851 |
| 1280x720 -> 1920x1080 | 0.855 |
Time depends on the output size only. v2fast (exact x2, thread per input pixel, D3D11, other host): 0.157 / 0.34 ms, 3-pass base 1.5 / 3.6 ms: this shader is ~2.4x v2fast
(thread per output pixel, so the 20x20 halo / 18x18 tensor work is repeated per 256 outputs instead of per 1024) and ~4x faster than the 3-pass base.
Idea not done: 2x2 outputs per thread for ratios near 2 (would bring it close to v2fast).
