# Sources

`ffx/ffx_a.h` and `ffx/ffx_fsr1.h` are AMD FidelityFX Super Resolution 1 (FSR 1), unmodified, MIT licence
(the licence text is in the header of each file; Copyright (c) 2021 Advanced Micro Devices, Inc.).

- Repository: https://github.com/GPUOpen-Effects/FidelityFX-FSR (official AMD repository)
- Commit: a21ffb8f6c13233ba336352bdff293894c706575 ("FidelityFX FSR v1.0.2"), path `ffx-fsr/`
- Blob SHAs: ffx_a.h d04bff55cbe5f0c77af7a39d6a3452f2744dc6f4, ffx_fsr1.h 4e0b3d548553e61eedd384021409f24e3eb74de3
- Downloaded with `gh api repos/GPUOpen-Effects/FidelityFX-FSR/contents/ffx-fsr/<file>` (raw), nothing was run
  except compiling the headers with dxc.

The wrapper `baselines.hlsl` (callbacks, entry points, constants) is written here. FSR's constants
(`FsrEasuCon`, `FsrRcasCon`) are computed in Python (`tools/baselines/gpu_baselines.py`) following the C code in
ffx_fsr1.h. The 4-texel gather FSR needs is emulated with four `Load`s, because the test harness has no sampler.
dxc needs `-HV 2018` for ffx_a.h (vector ternary).

Bicubic (Keys a = -0.5) and Lanczos-3 are written here; they match the numpy `resize()` of ChanceLM
(mean abs diff < 3e-5 / 255 at 1x..2x on a test picture).
