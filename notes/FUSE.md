# Fused ChanceScale (single pass), results

Shader: shaders/chancescale/chancescale_fused.hlsl, entry CSMain. No Ycc/JJ buffers. Groupshared: input YCbCr tile
(GS/2+6)^2, cubic luma tile (GS+6)^2, optional gradient-product tile (GS+4)^2 (define TILE_GRAD). Cubic x2 uses
constant Keys weights per phase (they sum to exactly 1, so the old division is dropped). Chroma is the cubic of the input.
Harness: test_gpu.py got `--group N` (workgroup side, must match the -DGS= define); default 16 changes nothing.

Run: --shader shaders/chancescale/chancescale_fused.hlsl --entries CSMain [--define TILE_GRAD] [--define GS=8 --group 8]

Accuracy: PASS in all variants, mean abs diff 0.00005/255 (same as the 3-pass 0.00006), also on an odd size 53x37.

GPU time per frame, ms, median of 3 runs (GTX 1660, shared with other agents: INDICATIVE only; the 3-pass baseline
had one run crash on a numpy DLL error, so it is a median of 2). Raw: notes/bench_fused_raw.txt.

| input -> output | base 3 passes | A16 | B16 (TILE_GRAD) | A8 | B8 |
|---|---|---|---|---|---|
| 320x180 -> 640x360 | 0.49 | 0.35 | 0.33 | 0.53 | 0.36 |
| 640x360 -> 1280x720 | 1.45 | 1.11 | 1.01 | 1.21 | 1.16 |
| 960x540 -> 1920x1080 | 3.40 | 2.82 | 2.33 | 2.91 | 2.55 |

Fastest: B16 (16x16 groups, gradient tile), about 30 to 33 percent less than the 3-pass baseline at all three sizes.
A16 (no gradient tile) gains 10 to 25 percent; spread between runs is large (e.g. A16 at 960x540: 2.43 to 5.29).
8x8 groups are slower than 16x16 (more halo overhead). The 7x7 filter fetch from global memory (divergent per
pixel) is still the dominant cost and is not changed here.
