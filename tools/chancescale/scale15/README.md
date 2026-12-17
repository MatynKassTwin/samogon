# ChanceScale 1.5x (720p -> 1080p in one step)

Experiment: a model and a shader for the ratio 3/2, so that 720p -> 1080p does not need the 1440p
intermediate and the extra down-scale. Files:

- `chancescale15.py`  numpy reference and trainer (a copy of ChanceLM `upscale.py` changed for 3/2).
- `gen_data.py`       renders training / test frames with the ChanceLM scene generator.
- `train_eval.py`     trains the model and compares it with Lanczos and with the current x2 approach.
- `test_gpu15.py`     runs `shaders/chancescale/chancescale15.hlsl` on the GPU and compares with the numpy reference.
- `../../../shaders/chancescale/chancescale15.hlsl` the shader (same three passes as `chancescale.hlsl`).

Model files and data are not committed (the ChanceLM code and data are private).

## What changed against x2

- Output pixel `o` reads the input at `(o + 0.5) / 1.5 - 0.5`; the base is the Keys cubic resize to the output size.
- The sub-pixel phase repeats every 3 output pixels (2 input pixels): `ph = (y % 3) * 3 + x % 3`, 9 phases, so
  16 angles x 5 strengths x 3 coherences x 9 = 2160 filters of 7x7 (x2 model: 960).
- Hash: same structure tensor on the base at output size. Strength edges are the quantiles of sqrt(l1) of the
  structure tensor (4 edges, equal-mass buckets; the shipped x2 model has 5 buckets but only 2 edges stored).
- Pattern table key: the 8 quantised differences of the 3x3 neighbourhood around the NEAREST input pixel,
  `(2 * o + 1) / 3` per axis (= round of the source position), times 9 plus the phase. 5^8 * 9 = 3.5M floats
  (13.5 MB), but only 0.64M entries were ever seen in training, the rest stay 0.
- Input size must be even (1.5 x input must be an integer). Both dimensions of the output are `in * 3 / 2`.

## Data (how the pairs are made)

One master picture M per frame is rendered at 3840x2160 (one ray per pixel, scene `ColorScene`, no HUD).
`truth = 2x2 box of M` (1920x1080) and `input = 3x3 box of M` (1280x720), both rounded to uint8. Both are box
filters of the same picture, so this is a clean 1.5x pair (a box filter by 1.5 does not exist on a pixel
grid, hence the common master). The x2 experiments of ChanceLM used the same kind of pair (truth supersampled,
input a box downscale of it).

- Train: 128 frames, 4 camera paths (path seeds 3, 11, 12, 13; 32 frames each, evenly along a 20 s path), scene seed 0.
- Test A: 6 frames, path seed 7, scene seed 0 (new path, same textures, the ChanceLM protocol).
- Test B: 4 frames, path seed 7, scene seed 1 (new path and new textures).

## Quality (PSNR in dB, mean over the test frames, 1280x720 -> 1920x1080)

| method | test A | test B |
|---|---|---|
| cubic | 40.13 | 41.49 |
| Lanczos-3 | 40.31 | 41.69 |
| ChanceScale x2 (shipped game model) + Lanczos-3 down to 1080 | 42.50 | 43.95 |
| direct 1.5, filters only (128 frames) | 41.18 | 42.27 |
| direct 1.5, filters + table (128 frames) | 42.66 | 43.95 |
| direct 1.5, filters + table, 32 training frames | 42.52 | 43.79 |

Gain over Lanczos: about +2.3 dB. The direct 1.5 model is level with the x2 + down-scale route (+0.16 dB on
A, equal on B), not clearly better. The pattern table gives most of the gain over plain filters (+1.5 dB).
Training frames matter a little (32 -> 128 frames: +0.14 dB on A, +0.16 on B). Test scenes are the ChanceLM
synthetic scene, which is easy (high PSNR for all methods); a different game will differ, and the x2 shipped
model was trained on the same scene generator. The Lanczos-3 down-scale used here is a proper low-pass one (kernel
stretched by 4/3).

## GPU

`test_gpu15.py` against the numpy reference (GTX 1660, Vulkan through dxc -spirv):
- synthetic 426x240 -> 639x360: mean abs diff 0.00014 /255 (PASS, threshold 0.05);
- a real test frame 1280x720 -> 1920x1080: mean abs diff 0.0029 /255, 0.1 % of pixels differ by more than 0.5
  (max 11.7: a bucket flips between float32 and float64 at a hash edge, same behaviour as the x2 shader).

Speed, GPU timestamps per frame, `--bench 100`, 3 runs, median (the GPU was shared with other jobs, so the
numbers are indicative, one run of three was doubled by contention):

| route | CSBase | CSGrad | CSApply | total |
|---|---|---|---|---|
| direct 1.5, 1280x720 -> 1920x1080 | 0.39 ms | 0.30 ms | 3.07 ms | 3.98 ms (runs: 3.76, 3.98, 6.68; 3.62 with the 128-frame model) |
| x2, 1280x720 -> 2560x1440 (current shader) | 0.69 ms | 0.55 ms | 4.56 ms | 5.80 ms (runs: 6.17, 5.80, 5.76) |

The direct route is about 1.5x faster than x2 and it also avoids the Lanczos down-scale pass (not timed here, one
more full-screen pass over 2560x1440 that would add on top of the x2 figure). Expect the same relative gain in a
real frame; the absolute cost is still about 4 ms on a GTX 1660 at 1080p output, so the speed work on CSApply
remains the main item.

## Reproduce

```
python gen_data.py --chancelm <ChanceLM>/src --out data --name train --path-seed 3 --scene-seed 0 --n 32   # also 11, 12, 13
python gen_data.py ... --name evalA --path-seed 7 --scene-seed 0 --n 6
python gen_data.py ... --name evalB --path-seed 7 --scene-seed 1 --n 4
python train_eval.py --chancelm <ChanceLM>/src --data data --train-name train,train11,train12,train13 \
    --model-out cs15.npz --game-model <ChanceLM>/tools/framegen/chancescale_game.npz
python test_gpu15.py --chancelm <ChanceLM>/src --model cs15.npz --dxc dxc.exe --h 720 --w 1280 --bench 100
```
The model is not exported to the engine binary format yet (`tools/chancescale/export_model.py` assumes x2 sizes).
