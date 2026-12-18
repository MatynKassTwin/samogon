# ChanceScale (HLSL)

Counted x2 upscaler (no neural network) by MatyanKass, from the ChanceLM project. Three compute passes
in `chancescale.hlsl`: cubic base in YCbCr, structure-tensor hash, one learned 7x7 filter per pixel plus a
pattern-table correction. Details and measurements: ChanceLM `results/framegen_lab.md` (private).

Measured by its author on a test scene (PSNR, higher is better): Lanczos-3 31.92 dB, ChanceScale with the
pattern table 32.76 dB. On photos: 28.59 against 29.26 dB. The gain over Lanczos is small; it is not a
replacement for FSR or DLSS. Its use is the "upscale and anti-alias in one step" variant (29.03 dB against
27.87 dB for Lanczos on an aliased render), which needs a model trained on aliased input.

## Status

- Compiles with dxc to DXIL (`cs_6_6`) and SPIR-V.
- `tools/chancescale/test_gpu.py` runs the three passes on a real GPU (Vulkan, through SPIR-V) and
  compares with the numpy reference: mean difference 0.00004 to 0.00008 out of 255 at 320x180 and
  1280x720, on an NVIDIA GTX 1660, with both shipped models.
- Speed on an NVIDIA GTX 1660 (Vulkan, GPU timestamps, idle GPU, 100 frames, `--bench 100`):

  | input -> output | CSBase | CSGrad | CSApply | total |
  |---|---|---|---|---|
  | 320x180 -> 640x360 | 0.063 ms | 0.035 ms | 0.371 ms | 0.47 ms |
  | 640x360 -> 1280x720 | 0.177 ms | 0.130 ms | 1.096 ms | 1.40 ms |
  | 960x540 -> 1920x1080 | 0.389 ms | 0.291 ms | 2.609 ms | 3.29 ms |

  CSApply (the 7x7 filter and the table) takes about 80 percent. In a game these passes share the GPU
  with rendering, so the real cost will be higher than on an idle card.
- **Not integrated into the engine yet.** There is no D3D12 pass in `crates/larp-gpu` and no real game image.

## Use

- Input: display-referred colour (after tone mapping), `InScale` = 255 for a 0..1 input.
- Dispatch each entry point (`CSBase`, `CSGrad`, `CSApply`) with ceil(OutW/16) x ceil(OutH/16) groups and
  a UAV barrier between passes. Intermediate buffers: two `H*W*3` float buffers at output size.
- Model: `tools/chancescale/export_model.py` converts the ChanceLM `.npz` to a flat binary.
- Constant buffer, resource bindings and the layout of the filter and table buffers are in the shader.

## Known limits

- Scale 2 and a 7x7 patch only.
- Three passes with full-size intermediate buffers; a fused version with shared memory is the next step.
- The shipped models use 5 strength buckets with 2 stored edges, so only 3 of them are reachable; this is
  how the models were saved and the shader matches the reference.

## Engine paths (FAST default, HIGH option)

The engine (`crates/larp-gpu/src/chancescale.rs`) runs `chancescale_fast_ratio.hlsl` (entry `CSFR`, ONE dispatch, no
working buffers, model file `chancescale_fast.csfr`, magic `CSFR`) by default, and the three passes of
`chancescale_ratio.hlsl` (model `chancescale.csm`, magic `CHSC`) with `LARP_CHANCESCALE_QUALITY=high`. The fast shader's
filter table is the constant buffer `Tab` at `b1` (576 uint4 = 9216 bytes): in the engine a root constant buffer view over a
default-heap buffer filled once (root constants hold only `Params`; 24 + 2 + 1 of 64 DWORDs). Bindings of the fast shader
in the engine's one root signature: `b0` Params (root constants), `b1` Tab (root CBV), table of t0 input, t2 pattern
table, u2 output (t1, u0, u1 null). The plain stretch `CSBlit` of `chancescale_ratio.hlsl` serves both paths.
