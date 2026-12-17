# ChanceScale coefficient storage variants

`chancescale_coef.hlsl` is `chancescale.hlsl` with switches for how CSApply reads the 960x49 filter taps and
the 5^8*4 correction table. Defaults (no defines) give the original behaviour. Packing code: `pack_filters`
and `pack_lut` in `tools/chancescale/export_model.py`; benchmark: `tools/chancescale/coef_bench.py`.

Defines: `FILT_MODE` 0 scalar floats, 1 float4 (stride 52 floats), 2 ByteAddressBuffer Load4, 3 half packed in
uint4 (stride 56 halves); `LUT_MODE` 0 float, 1 half, 2 int8 times `LutScale`; `PREFETCH=1` gathers the 49 luma
taps into registers first. The constant buffer gained a trailing `float LutScale` (96 bytes now).

## Result (NVIDIA GTX 1660, 1280x720 output, GPU timestamps, shared GPU: indicative only)

Median of 7 interleaved rounds of 40 frames. PSNR: mean of 3 frames of the synthetic scene (ChanceLM ColorScene,
frames 15, 40, 55, 160x90 -> 320x180, truth = the 2x supersampled frame). The numpy reference gives
30.025 dB with the table and 29.599 dB without. "diff" = mean abs difference to the numpy reference (/255).

| variant | diff | PSNR dB | CSApply ms | total ms | coefficient bytes |
|---|---|---|---|---|---|
| base (scalar, f32 table) | 0.00012 | 30.025 | 1.22 | 1.54 | 6.44 MB |
| no table (UseLut 0) | 0.00012 | 29.599 | 1.14 | 1.44 | 6.44 MB |
| f4 (13 float4 loads) | 0.00012 | 30.025 | 0.98 | 1.29 | 6.45 MB |
| fhalf (7 uint4 loads, half) | 0.312 | 30.013 | 0.75 | 1.07 | 6.36 MB |
| fhalf + prefetch | 0.312 | 30.013 | 0.80 | 1.13 | 6.36 MB |
| fhalf + table half | 0.312 | 30.013 | 0.81 | 1.12 | 3.23 MB |
| table half | 0.00023 | 30.025 | 1.19 | 1.50 | 3.31 MB |
| table int8 (scale 0.235) | 0.047 | 30.025 | 1.19 | 1.50 | 1.75 MB |

An earlier 5-round run (all 13 variants, in `table1.md`) agrees: f4 1.16, ByteAddressBuffer 1.43 (no gain), prefetch
1.47 (no gain), fhalf 0.93, base 1.47 (the GPU was busier then, so compare within a run, not across runs).

## What it means

- Float4 loads (a): about -20 percent CSApply, bit-identical output. Padding to 52 floats costs 12 KB.
- ByteAddressBuffer Load4 on the unpadded stride-49 data (a): no gain here (Vulkan lowers it to scalar loads).
- Half filters (b): about -38 percent CSApply, -30 percent total. Cost: mean diff 0.31/255 to the reference and
  -0.012 dB PSNR on the scene. The diff is above the 0.05 PASS threshold of test_gpu.py, which targets bit
  agreement; visually it is invisible. Adopt as an option, not as the default for conformance tests.
- Table (c): costs about 0.09 ms of 1.2 (7 percent) and gives +0.43 dB on this scene, so keep it. Packing it to half
  or int8 gives no speed gain here (the random read already hits cache) and no PSNR loss (int8 diff 0.047/255);
  its value is memory: 6.25 MB -> 3.1 MB (half) or 1.56 MB (int8).
- Prefetch (d): no gain (the compiler already hoists the loads); slightly worse with half.
- Order of the run-to-run noise: a few percent; the ranking f4 < base and fhalf < f4 was stable in all three runs.

Not tested: int8/half filters on the second model (`chancescale_photo.npz`) and a real game frame.
`export_model.py --filters half --lut int8 in.npz out.csm` writes the packed file (header version 2).
