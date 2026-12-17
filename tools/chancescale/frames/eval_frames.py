"""Compare upscalers on real (or synthetic) full-resolution PNG frames.

    python eval_frames.py <frames_dir> --model model.npz --dxc <dxc.exe> --out <out_dir>
        [--factor 2|1.5] [--input-mode box|aliased] [--shader f.hlsl] [--define X] [--every N]
        [--crop x,y,w,h] [--no-gpu]

For every PNG: low-res input (see common.make_lr) -> bicubic, Lanczos-3 (numpy), ChanceScale (GPU, the HLSL
passes via dxc -spirv + wgpu, or numpy with --no-gpu) -> PSNR and SSIM (luma, window 7) against the PNG.
Writes results.csv, summary.md and crops/<frame>.png (left to right: truth | bicubic | Lanczos | ChanceScale, 4x nearest zoom).
Factor 1.5: ChanceScale is x2 only, so the 2x result is resized back to the frame size with Lanczos (numpy);
bicubic/Lanczos go straight to the frame size. FSR1 is not included (see README)."""
import argparse, csv, pathlib, time
import numpy as np

import common as C
import pngio
from chancelm_upscale import ChanceScale

ap = argparse.ArgumentParser()
ap.add_argument("frames"); ap.add_argument("--model", required=True)
ap.add_argument("--out", required=True)
ap.add_argument("--dxc", default="dxc"); ap.add_argument("--shader", default=str(pathlib.Path(__file__).resolve().parents[3] / "shaders" / "chancescale" / "chancescale.hlsl"))
ap.add_argument("--entries", default="CSBase,CSGrad,CSApply"); ap.add_argument("--define", action="append", default=[])
ap.add_argument("--factor", type=float, default=2.0, choices=[2.0, 1.5])
ap.add_argument("--input-mode", default="box", choices=["box", "aliased"])
ap.add_argument("--every", type=int, default=1, help="use every N-th frame")
ap.add_argument("--crop", help="x,y,w,h in frame pixels (default: highest edge energy, 128x72)")
ap.add_argument("--no-gpu", action="store_true", help="numpy reference instead of the GPU (slow)")
ap.add_argument("--zoom", type=int, default=4)
a = ap.parse_args()

out = pathlib.Path(a.out); (out / "crops").mkdir(parents=True, exist_ok=True)
m = ChanceScale.load(a.model)
gpu = None
if not a.no_gpu:
    from gpu_cs import GpuChanceScale  # needs wgpu
    gpu = GpuChanceScale(m, a.dxc, a.shader, a.entries, a.define)
    print("GPU:", gpu.gpu_name)
files = C.list_frames(a.frames, a.every)
assert files, "no PNG files"
rows, names = [], ["bicubic", "lanczos", "chancescale"]
for f in files:
    t = C.load_png(f); H, W = t.shape[:2]
    lr = C.make_lr(t, a.factor, a.input_mode)
    t0 = time.perf_counter()
    cs = gpu.upscale(lr) if gpu else m.upscale(lr)
    tcs = time.perf_counter() - t0
    res = {"bicubic": C.bicubic(lr, H, W), "lanczos": C.lanczos(lr, H, W), "chancescale": C.fit_to(cs, H, W)}
    row = {"frame": f.name, "size": f"{W}x{H}"}
    for k, v in res.items():
        row[f"psnr_{k}"] = C.psnr(v, t); row[f"ssim_{k}"] = C.ssim(v, t)
    row["cs_seconds"] = tcs
    rows.append(row)
    if a.crop:
        cx, cy, cw, ch = (int(v) for v in a.crop.split(","))
    else:
        cw, ch = 128, 72; cx, cy = C.edge_crop(t, cw, ch)
    z = a.zoom  # panels left to right: truth | bicubic | lanczos | chancescale (no text drawn; PSNR is in results.csv)
    panels = [t] + [res[k] for k in names]
    img = np.concatenate([np.repeat(np.repeat(np.clip(np.rint(v[cy : cy + ch, cx : cx + cw]), 0, 255), z, 0), z, 1) for v in panels], 1)
    pngio.imsave(out / "crops" / (f.stem + ".png"), img.astype(np.uint8))
    print(f"{f.name} " + " ".join(f"{k} {row['psnr_' + k]:.2f}/{row['ssim_' + k]:.4f}" for k in names) + f" crop {cx},{cy}")
with open(out / "results.csv", "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=list(rows[0])); w.writeheader(); w.writerows(rows)
mean = lambda k: float(np.mean([r[k] for r in rows]))  # noqa: E731
md = [f"# Frame evaluation", "", f"- frames: {len(rows)} from `{a.frames}`, input: factor {a.factor}, mode {a.input_mode}",
      f"- model: `{a.model}`; ChanceScale on {'numpy' if a.no_gpu else 'GPU ' + gpu.gpu_name}",
      "- PSNR over RGB (output rounded to 8 bit), SSIM on luma, window 7; mean over frames", "",
      "| method | PSNR dB | SSIM |", "|---|---|---|"]
for k in names:
    md.append(f"| {k} | {mean('psnr_' + k):.2f} | {mean('ssim_' + k):.4f} |")
d = [r["psnr_chancescale"] - r["psnr_lanczos"] for r in rows]
md += ["", f"ChanceScale minus Lanczos: mean {np.mean(d):+.2f} dB, min {np.min(d):+.2f}, max {np.max(d):+.2f}; "
       f"better on {sum(x > 0 for x in d)} of {len(d)} frames.", "",
       f"ChanceScale time per frame ({'numpy, 1 core' if a.no_gpu else 'GPU, incl. upload/readback and buffer creation'}): {np.median([r['cs_seconds'] for r in rows]) * 1000:.0f} ms (median, not a GPU benchmark)."]
(out / "summary.md").write_text("\n".join(md) + "\n", encoding="utf-8")
print("\n".join(md))
