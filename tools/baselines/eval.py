"""Quality evaluation: PSNR (RGB) and SSIM (luma, window 7) of bicubic / Lanczos-3 / EASU / FSR 1 / ChanceScale.

Frames come from make_frames.py. ChanceScale is run through tools/chancescale/test_gpu.py (GPU result saved to
.npy); for the 1.5x track it is x2 followed by a Lanczos downscale (same as cs_images/make1080.py).
"""
import argparse, json, pathlib, subprocess, sys
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
from gpu_baselines import Runner  # noqa: E402


def luma(a):
    return a @ np.array([0.299, 0.587, 0.114])


def box(a, k):
    c = np.cumsum(np.cumsum(np.pad(a, ((1, 0), (1, 0))), 0), 1)
    return (c[k:, k:] - c[:-k, k:] - c[k:, :-k] + c[:-k, :-k]) / (k * k)


def ssim(a, b, k=7):
    x, y = luma(np.clip(a, 0, 255)), luma(np.clip(b, 0, 255))
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    mx, my = box(x, k), box(y, k)
    vx, vy, cxy = box(x * x, k) - mx * mx, box(y * y, k) - my * my, box(x * y, k) - mx * my
    n = k * k / (k * k - 1.0)  # unbiased covariance, as in skimage default
    s = ((2 * mx * my + c1) * (2 * n * cxy + c2)) / ((mx * mx + my * my + c1) * (n * (vx + vy) + c2))
    return float(s.mean())


def psnr(a, b):
    return float(10 * np.log10(255.0**2 / np.mean((np.clip(a, 0, 255) - b) ** 2)))


def run_cs(a, lr, name):
    inp, out = pathlib.Path(a.work) / f"{name}_in.npy", pathlib.Path(a.work) / f"{name}_cs.npy"
    if not out.exists():
        np.save(inp, lr.astype(np.float64))
        r = subprocess.run([sys.executable, str(ROOT / "tools/chancescale/test_gpu.py"), "--chancelm", a.chancelm, "--model", a.model,
                            "--dxc", a.dxc, "--input", str(inp), "--save", str(out)], capture_output=True, text=True)
        assert "PASS" in r.stdout, r.stdout + r.stderr[-500:]
    return np.load(out).astype(np.float64)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True); ap.add_argument("--model", required=True); ap.add_argument("--dxc", required=True)
    ap.add_argument("--work", required=True); ap.add_argument("--track", choices=["sm", "hd"], required=True)
    ap.add_argument("--frames", default="5,15,25,35,45,55"); ap.add_argument("--json")
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    from chancelm.upscale import resize

    run = Runner(a.dxc)
    res = {}
    for idx in a.frames.split(","):
        tr = np.load(f"{a.work}/{a.track}_truth_{idx}.npy" if a.track == "hd" else f"{a.work}/sm_truth_{idx}.npy").astype(np.float64)
        lr = np.load(f"{a.work}/{a.track}_lr_{idx}.npy" if a.track == "hd" else f"{a.work}/sm_lr_{idx}.npy").astype(np.float64)
        H, W = tr.shape[:2]
        outs = {m: run.upscale(m, lr, H, W) for m in ("bicubic", "lanczos3", "easu", "fsr1")}
        cs = run_cs(a, lr, f"{a.track}{idx}")
        outs["chancescale"] = cs if cs.shape[0] == H else resize(cs, H, W, "lanczos")
        for m, o in outs.items():
            res.setdefault(m, []).append((psnr(o, tr), ssim(o, tr)))
        np.save(f"{a.work}/{a.track}_out_{idx}.npy", np.stack([outs[m] for m in ("bicubic", "lanczos3", "easu", "fsr1", "chancescale")]).astype(np.float16))
        print("frame", idx, {m: [round(v, 3) for v in res[m][-1]] for m in res}, flush=True)
    print(f"\ntrack {a.track}: mean over {len(a.frames.split(','))} frames   PSNR dB / SSIM")
    for m, v in res.items():
        v = np.array(v)
        print(f"  {m:12s} {v[:, 0].mean():6.2f}  {v[:, 1].mean():.4f}   (min PSNR {v[:, 0].min():.2f})")
    if a.json:
        json.dump(res, open(a.json, "w"))


main()
