# Low-level tuning of the three-pass ChanceScale shader (branch opt/half)

All variants are macros in `shaders/chancescale/chancescale.hlsl`; with no macro the output is the baseline.
Harness: `test_gpu.py --group GXxGY --define NAME --dxcflag FLAG`; `sweep.py` runs 3 repeats and takes the median;
`bucket_check.py` compares the angle bucket against numpy.

Measured on a GTX 1660 shared with other agents, input 640x360 -> output 1280x720, 100 frames, median of 3 runs.
Numbers are indicative (noise is about +-0.05 ms; the same baseline gave 1.40 to 1.45 ms).
Per-pass GPU ms: Base / Grad / Apply, then total. diff = mean abs diff vs numpy /255 (PASS < 0.05).

| variant | Base | Grad | Apply | total | diff | note |
|---|---|---|---|---|---|---|
| baseline 16x16 | 0.177 | 0.131 | 1.10 | 1.40-1.45 | 0.00005 | |
| group 8x8 | 0.177 | 0.133 | 1.595 | 1.90 | 0.00005 | worse |
| group 16x8 | 0.177 | 0.131 | 1.241 | 1.58 | 0.00005 | worse |
| group 32x8 (no tile) | 0.176 | 0.130 | 0.998 | 1.30 | 0.00005 | -9 % |
| group 32x4 (no tile) | 0.175 | 0.131 | 1.086 | 1.39 | 0.00005 | same |
| PRECW (constant cubic weights, no divide) | 0.175 | 0.131 | 1.188 | 1.50 | 0.00005 | no gain (CSBase is memory bound, not ALU) |
| CMPBUCKET (no atan2) | 0.177 | 0.131 | 1.218 | 1.53 | 0.00005 | no gain; 0 bucket mismatches in 3.0 M pixels |
| LUTBRANCH ([branch] on UseLut) | 0.178 | 0.131 | 1.197 | 1.51 | 0.00005 | no gain (compiler already does it) |
| HALFDOT, min16float without 16-bit types | - | - | 1.182 | 1.51 | 0.00005 | no gain: dxc keeps fp32 |
| HALFDOT + `-enable-16bit-types` | | | | | | does not load: wgpu/naga rejects the Float16 SPIR-V type |
| TILE 16x16 (groupshared Y and JJ) | 0.176 | 0.131 | 1.009 | 1.32 | 0.00005 | -9 % |
| TILE 32x8 | 0.177 | 0.130 | 0.831 | 1.14 | 0.00005 | **-21 %** (best) |
| TILE 32x4 | 0.176 | 0.131 | 0.864 | 1.17 | 0.00005 | |
| TILE 32x16 | 0.177 | 0.131 | 0.840 | 1.15 | 0.00005 | |
| TILE 64x4 | 0.180 | 0.130 | 0.901 | 1.21 | 0.00005 | |
| PACKYCC (Y,Cb as half) | 0.176 | 0.090 | 1.095 | 1.36 | 0.126 | FAIL: Y in half (0.06 error near 255) breaks accuracy |
| PACKJJ (gx2, gy2, gxgy as half, 8 B/pixel) | 0.198 | 0.109 | 0.987 | 1.28 | 0.00014 | PASS, small gain over baseline |
| TILE 32x8 + PACKJJ | 0.177 | 0.109 | 0.880 | 1.17 | 0.00014 | Grad faster, Apply slower: no net change |
| TILE 32x8 + CMPBUCKET + PRECW | 0.176 | 0.130 | 0.854 | 1.16 | 0.00005 | no extra gain |
| TILE 32x8 + all | 0.176 | 0.109 | 0.939 | 1.22 | 0.00014 | worse than TILE 32x8 alone |

Combined best: `-DTILE -DGROUP_X=32 -DGROUP_Y=8` (dispatch ceil(W/32) x ceil(H/8)): about 1.14 ms vs 1.40-1.45 ms,
same accuracy (mean diff 0.00005/255), and the accuracy was also checked on 320x180 (default) output.
The other micro-optimisations (precomputed weights, comparison buckets, branch hints, half math) gave nothing
measurable: CSApply is limited by the 49 divergent Filters loads and the neighbour loads, not by ALU.
Remaining idea not tried: stage the Filters row per bucket in shared memory is not possible (data-dependent), so the
next lever is fusing or reducing memory traffic (other branches).
