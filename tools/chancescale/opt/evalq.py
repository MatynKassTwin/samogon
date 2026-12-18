"""PSNR + SSIM of the fast-ratio model (numpy ref) vs Lanczos and bicubic, engine frames + held-out.
usage: evalq.py <ChanceLM src> <model.npz> --te te.npz --engine models/ratio [--variant NAME] [--fp16]"""
import argparse, pathlib, sys
import numpy as np
ap = argparse.ArgumentParser()
ap.add_argument("chancelm"); ap.add_argument("model")
ap.add_argument("--te"); ap.add_argument("--engine"); ap.add_argument("--nframes", type=int, default=10)
ap.add_argument("--fp16", action="store_true"); ap.add_argument("--variant", default="base")
ap.add_argument("--ratios", default="1.5,2.0,3.0")
a = ap.parse_args()
H_ = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, a.chancelm); sys.path.insert(0, str(H_)); sys.path.insert(0, str(H_.parent / "fastratio")); sys.path.insert(0, str(H_.parent / "ratio"))
from chancelm.upscale import resize
from frmodel import FR
from sizes import area_resize, psnr
import post

def box(x, k):
    p = k // 2
    xp = np.pad(x, ((p, p), (p, p)), mode="reflect")
    c = np.cumsum(np.cumsum(np.pad(xp, ((1, 0), (1, 0))), 0), 1)
    return (c[k:, k:] - c[:-k, k:] - c[k:, :-k] + c[:-k, :-k]) / (k * k)

def ssim(a_, b_):
    a_ = a_.astype(np.float64); b_ = b_.astype(np.float64)
    ya = a_ @ [.299, .587, .114]; yb = b_ @ [.299, .587, .114]
    C1, C2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    k = 7
    ma, mb = box(ya, k), box(yb, k)
    va, vb, cab = box(ya * ya, k) - ma * ma, box(yb * yb, k) - mb * mb, box(ya * yb, k) - ma * mb
    s = ((2 * ma * mb + C1) * (2 * cab + C2)) / ((ma * ma + mb * mb + C1) * (va + vb + C2))
    return float(s.mean())

m = FR.load(a.model)
def run_model(lr, H, W):
    return post.apply(m, lr, H, W, a.variant, a.fp16)
rows = {}
def acc(key, lr, t):
    H, W = t.shape[:2]
    outs = {"model": run_model(lr, H, W), "lanczos": resize(lr, H, W, "lanczos"), "bicubic": resize(lr, H, W, "cubic")}
    for n, o in outs.items():
        o = np.clip(o, 0, 255)
        rows.setdefault(key, {}).setdefault(n, []).append((psnr(o, t), ssim(o, t)))
if a.te:
    te = np.load(a.te)["clean"].astype(np.float64); te = te[:: max(1, len(te) // a.nframes)]
    for R in (float(r) for r in a.ratios.split(",")):
        for f in te:
            H, W = f.shape[:2]
            acc(f"held R{R}", area_resize(f, int(round(H / R)), int(round(W / R))), f)
if a.engine:
    for out, rw, rh in [("720p", 640, 368), ("720p", 848, 480), ("1080p", 960, 544), ("1080p", 1280, 720), ("1080p", 640, 368)]:
        for fr in (15, 40, 55):
            t = np.load(f"{a.engine}/truth_{out}_{fr}.npy").astype(np.float64)
            acc(f"eng {rw}x{rh}->{t.shape[1]}x{t.shape[0]}", area_resize(t, rh, rw), t)
tot = {}
for k, d in rows.items():
    print(f"{k:28s}" + "  ".join(f"{n} {np.mean([x[0] for x in v]):.3f}/{np.mean([x[1] for x in v]):.4f}" for n, v in d.items()))
    for n, v in d.items(): tot.setdefault(n, []).extend(v)
print("MEAN(all)  " + "  ".join(f"{n} {np.mean([x[0] for x in v]):.3f}/{np.mean([x[1] for x in v]):.4f}" for n, v in tot.items()))
