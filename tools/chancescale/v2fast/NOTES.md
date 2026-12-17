# ChanceScale V2-FAST (branch w2/v2fast)

Model: small model of opt/small = 3x3 patch, 8 angles, 3 strength x 3 coherence buckets, tensor hash at INPUT resolution
with a 3-tap blur, pattern table kept (5^8 keys x 4 phases). Shader: `shaders/chancescale/chancescale_v2fast.hlsl`,
ONE compute pass (entry `CSV2`), one thread per input pixel (= 2x2 output pixels), 16x16 group = 32x32 output tile.
Everything between input and output lives in groupshared memory (about 16 KB, +5.8 KB with FT=2):
20x20 input luma/chroma halo, 18x18 gradient products, 3x3 blur -> bucket, separable cubic x2 luma of the 34x34
output halo (cubic weights are constant per output phase), cubic chroma from the tile, 4 phase filters, pattern table
(one float4 read gives all 4 phases), RGB out. Borders reproduce the reference exactly (np.gradient one-sided edges,
edge-padded blur, clamped cubic).

## Files
- `shaders/chancescale/chancescale_v2fast.hlsl` (header documents the options FT=0..3, HASH_PASS, packing).
- `tools/chancescale/export_v2fast.py` packs the model (float4 or half, bucket-major: 4 phases x 9 taps = 36 values,
  20 uints per bucket) to a flat `.csm` (version 3); the table is only 5.76 KB (half) / 10.4 KB (float).
- `tools/chancescale/test_d3d_v2fast.py` GPU test/bench, `v2fast/d3dhost.cs` the D3D11 host, `v2fast/bench_all.py`,
  `v2fast/eval_frames.py`; `tools/chancescale/small/*` and `chancescale_small.hlsl` are the opt/small files (model code, data).
- Models/frames are NOT committed. Regenerated in `samogon-work/models/v2fast`: `m_p3a8low3.npz` (this model),
  `m_p7a8low5.npz`, `m_p5a8low3.npz` (the other two picks of opt/small).

## Regenerated models (gen_data.py: seed 3 at 30/40/60 fps, 20 s, every 6th frame = 434 frames; held-out seed 7, 20 fps, 20 s,
every 10th = 40 frames; the same frame counts as opt/small, nothing reduced). Held-out PSNR with table, numpy:
3x3 a8 low3 33.016 (opt/small: 33.016), 7x7 a8 low5 33.047 (33.047), 5x5 a8 low3 33.024 (33.024); Lanczos 32.282.
So the regeneration reproduces opt/small exactly.

## Correctness (GPU, GTX 1660, Direct3D 11, fxc cs_5_0)
- FT=0 (float filters) vs numpy reference of the model: mean abs diff 0.00002 /255, max < 0.001 (160x90 synthetic).
- FT=1/2/3 (half filters) vs numpy reference with filters rounded to fp16 (what the GPU sees): mean 0.0003..0.0005 /255, max 0.06
  (PASS, threshold 0.05). Versus the exact float reference: 0.050..0.055 /255, max 0.35 (that is the fp16 rounding; the
  PSNR cost is not measurable at 3 decimals, see below).
- Frames 15/40/55 (recipes/frames, 160x90 -> 320x180), FT=3: GPU 30.030 dB mean, Lanczos 29.442, gain +0.589 dB; mean diff to reference 0.00013 /255.
- Held-out scene seed 7, 40 frames, FT=3: GPU 33.015 dB, Lanczos 32.282, gain +0.733 dB (numpy float: 33.016); max per-frame diff 0.0026 /255.
- Two-pass variant (HASH_PASS=1) gives the same output. Odd sizes: 90 rows is not a multiple of 16: handled and tested.
- fxc -T cs_5_1 compiles every entry for FT=0,1,2,3 and HASH_PASS 0/1 with no errors (compile only; not run on D3D12: the host is D3D11).

## Speed (ms, GPU timestamps, median of 3 runs x 50 frames, 2 interleaved rounds; GPU shared, indicative)
Same host for every row. "base" = chancescale.hlsl 3 passes with the 7x7 game model; "small" = wave-1 small variant
(CSBase, CSGradL, CSHashL, CSApply, 3x3 model, FT-less float filters).

| variant | 640x360 | 1280x720 | 1920x1080 |
|---|---|---|---|
| base 3-pass | 0.48 | 1.48 / 1.82 | 3.63 / 3.50 |
| small (wave 1, 4 passes) | 0.15 / 0.16 | 0.61 / 0.59 | 1.35 / 1.32 |
| v2fast FT=0 (float4 global, exact) | 0.057 | 0.200 | 0.51 / 0.46 |
| v2fast FT=1 (half, global uint4) | 0.052 | 0.18 / 0.20 | 0.41 |
| v2fast FT=2 (half, groupshared copy) | 0.055 | 0.18 | 0.38 |
| **v2fast FT=3 (half, constant buffer), default** | **0.049** | **0.157** | **0.34 / 0.36** |
| v2fast FT=1 + separate hash pass | 0.063 | 0.20 / 0.22 | 0.50 / 0.49 |

v2fast (FT=3) is about 9-10x faster than the 3-pass baseline and about 3.7-3.9x faster than the wave-1 small variant,
at 1280x720: 0.157 ms against 1.5 (base) and 0.59 (small). Baseline and small numbers agree with the earlier Vulkan runs
(0.47/1.40/3.29 and 0.49 at 720p), so the D3D11 host is comparable.

Findings:
- Fusing everything into one pass is worth it: with the low-resolution hash kept in groupshared memory the fused pass beats
  a separate small hash pass (0.157 vs 0.20 ms at 720p): the extra pass costs more (launch, global write/read) than the
  4x-redundant-free in-tile recompute of the 18x18 gradient halo.
- The table in a constant buffer wins (-12 percent vs global half, -22 percent vs float4 global at 720p); the groupshared copy
  is in between (the copy costs a barrier and LDS). Half packing alone is -10..-20 percent over float4.
- The pattern table read is not a bottleneck any more: turning it off (UseLut 0) changes 0.158 to 0.158 ms at 720p.
- Not explored: group shapes other than 16x16 / thread per input pixel, packing the table in float16x2 across phases,
  replacing atan2 (would change bucketing), fp16 math in the tile, 64-bit loads. Time per output pixel is now about 0.17 ns at 720p.

## What was not run
- D3D12 / cs_5_1 execution (only compile). Vulkan path: wgpu is not installed on this machine, so the old wgpu harness could
  not be used; the HLSL keeps the `[[vk::binding]]` macros (bindings 0,1,4,5,6,7 and 8 for FT=3) but the SPIR-V build was not tested.
- Real game frames; only the synthetic ChanceLM scene (one training seed, one held-out seed).
- Chroma stays plain cubic as in the model (same as reference).
