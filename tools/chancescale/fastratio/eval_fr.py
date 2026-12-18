"""PSNR of a trained model (numpy float64) against Lanczos at several ratios.
usage: eval_fr.py <ChanceLM src> <model.npz> [--te te.npz] [--engine models/ratio dir with truth_{720p,1080p}_{15,40,55}.npy] [--fp16] [--nframes 20]
Part 1: held-out frames (te.npz, 320x180 truth, other scene seed than training) at ratios 1.33 1.5 1.7 1.985 2.0 2.5 3.0
Part 2: engine render sizes (truth 1280x720 / 1920x1080, frames 15/40/55 with HUD)."""
import argparse
import json
import pathlib
import sys

import numpy as np

ap = argparse.ArgumentParser()
ap.add_argument("chancelm"); ap.add_argument("model")
ap.add_argument("--te", default=None); ap.add_argument("--engine", default=None)
ap.add_argument("--nframes", type=int, default=20); ap.add_argument("--fp16", action="store_true")
ap.add_argument("--nbclamp", action="store_true"); ap.add_argument("--ratios", default="1.33,1.5,1.7,1.985,2.0,2.5,3.0")
a = ap.parse_args()
sys.path.insert(0, a.chancelm); sys.path.insert(0, str(pathlib.Path(__file__).parent)); sys.path.insert(0, str(pathlib.Path(__file__).parents[1] / "ratio"))
from chancelm.upscale import resize  # noqa: E402
from frmodel import FR  # noqa: E402
from sizes import area_resize, psnr  # noqa: E402

m = FR.load(a.model)
res = {}
if a.te:
    te = np.load(a.te)["clean"].astype(np.float64)
    te = te[:: max(1, len(te) // a.nframes)]
    for R in (float(r) for r in a.ratios.split(",")):
        c, l = [], []
        for f in te:
            H, W = f.shape[:2]
            lr = area_resize(f, int(round(H / R)), int(round(W / R)))
            c.append(psnr(m.upscale_r(lr, H, W, fp16=a.fp16, nbclamp=a.nbclamp), f)); l.append(psnr(resize(lr, H, W, "lanczos"), f))
        res[f"R{R}"] = (float(np.mean(c)), float(np.mean(l)))
        print(f"held-out 320x180 ratio {R}: model {np.mean(c):.3f} Lanczos {np.mean(l):.3f} gain {np.mean(c)-np.mean(l):+.3f}", flush=True)
if a.engine:
    cfgs = [("720p", 640, 368), ("720p", 848, 480), ("1080p", 960, 544), ("1080p", 1280, 720), ("1080p", 640, 368)]
    for out, rw, rh in cfgs:
        c, l = [], []
        for fr in (15, 40, 55):
            t = np.load(f"{a.engine}/truth_{out}_{fr}.npy").astype(np.float64)
            H, W = t.shape[:2]
            lr = area_resize(t, rh, rw)
            c.append(psnr(m.upscale_r(lr, H, W, fp16=a.fp16, nbclamp=a.nbclamp), t)); l.append(psnr(resize(lr, H, W, "lanczos"), t))
        res[f"{rw}x{rh}->{W}x{H}"] = (float(np.mean(c)), float(np.mean(l)))
        print(f"engine {rw}x{rh} -> {W}x{H} (ratio {W/rw:.3f}x{H/rh:.3f}): model {np.mean(c):.3f} Lanczos {np.mean(l):.3f} gain {np.mean(c)-np.mean(l):+.3f}", flush=True)
print(json.dumps(res))
