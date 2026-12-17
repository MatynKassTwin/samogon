# chancescale_v2.hlsl (wave 2, v2exact)

One pass, entry CSMain, full shipped model (7x7, 16 angles, hash at output resolution, pattern table).
Fused tiles from opt/fuse (16x16 group, input tile, cubic-luma tile, gradient-product tile) plus coefficient
reads from opt/coef. Macros: GS (16), TILE_GRAD (1), FILT_MODE (1 exact float4 default, 3 half-packed, 0 plain float),
LUT_MODE (0 float, 1 half, 2 int8). Constant buffer: the 96-byte layout of chancescale_coef.hlsl (LutScale at 80).
Packing: tools/chancescale/export_model.py (from opt/coef); test_gpu.py got --pack f32|f4|half, --lutpack, --group,
and prints PSNR vs the matching truth file when --input lrNN.npy has a truthNN.npy beside it.

## Run
python tools/chancescale/test_gpu.py --chancelm <ChanceLM>/src --model <npz> --dxc <dxc.exe> \
  --shader shaders/chancescale/chancescale_v2.hlsl --entries CSMain --pack f4          (exact)
  ... --pack half --define FILT_MODE=3                                                   (half)

## Verified (GTX 1660, wgpu through dxc -spirv)
- exact (FILT_MODE=1): PASS 160x90 (diff 0.00006/255), 320x180 (0.00005), odd 53x37 (0.00010).
- half (FILT_MODE=3): 160x90 synthetic diff 0.154/255 PASS (threshold 0.4 for half). Odd size half: NOT RUN.
- fxc -T cs_5_1 compiles all of FILT_MODE 0/1/3 and TILE_GRAD 0/1: no errors. Only warnings (X3078 sequential
  loop variable names, X3556 integer divide). A cs_5_1 .cso is produced.

## NOT RUN (the python wgpu package disappeared from the machine mid-task: C:/Python314 and the user site no longer
contain it, so the GPU harness cannot start; installing is forbidden)
- PSNR on frames 15/40/55 (expected from coef numbers: ~0.31/255, -0.012 dB).
- ms timings at 640x360 / 1280x720 / 1920x1080 for baseline, v2 exact, v2 half. Wave-1 numbers for reference
  only: opt/fuse B16 0.33 / 1.01 / 2.33 ms vs 3-pass 0.49 / 1.45 / 3.40; opt/coef half -38 percent on CSApply.
