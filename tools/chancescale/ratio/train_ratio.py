"""Train ChanceScale filters for non-exact ratios (mixed-ratio or phase-jitter) with the nearest-phase rule.
usage: train_ratio.py <ChanceLM src> <gen dir> <out.npz> --mode mixed|jitter|x2 [--lo 1.3 --hi 2.7 --reps 2]
Edges (strength/coherence) are taken from the shipped x2 model so the shader constants stay the same."""
import sys, argparse, json, time, pathlib
import numpy as np
ap = argparse.ArgumentParser()
ap.add_argument("chancelm"); ap.add_argument("gen"); ap.add_argument("out")
ap.add_argument("--mode", default="mixed"); ap.add_argument("--lo", type=float, default=1.3); ap.add_argument("--hi", type=float, default=2.7)
ap.add_argument("--nph", type=int, default=2); ap.add_argument("--reps", type=int, default=2); ap.add_argument("--base", required=True, help="shipped x2 npz for edges")
ap.add_argument("--frames", default=None, help="dir with truth15/40/55.npy for the quick eval")
a = ap.parse_args()
sys.path.insert(0, a.chancelm); sys.path.insert(0, str(pathlib.Path(__file__).parent))
from chancelm.upscale import downscale, resize, to_ycc
from csratio import CSRatio, nearest_phase
from sizes import area_resize, psnr

rng = np.random.default_rng(1)
tr = np.concatenate([np.load(f"{a.gen}/tr{f}.npz")["clean"] for f in (30, 40, 60)]).astype(np.float64)
ys = [to_ycc(f)[..., 0] for f in tr]
ref = CSRatio.load(a.base)
m = CSRatio(a.nph, 7, ref.na, ref.ns, ref.nc)
m.str_edges, m.coh_edges = ref.str_edges, ref.coh_edges


def pair(y):
    H, W = y.shape
    if a.mode == "x2":
        return downscale(y, 2)
    if a.mode == "jitter":  # LR grid shifted against the HR target by -1..1 HR px (= +-0.5 LR px)
        oy, ox = rng.integers(-1, 2, 2)
        p = np.pad(y, 2, mode="edge")
        return downscale(p[2 + oy : 2 + oy + H, 2 + ox : 2 + ox + W], 2)
    R = rng.uniform(a.lo, a.hi)
    return area_resize(y, int(round(H / R)), int(round(W / R)))


def add(hr, lr):
    H, W = hr.shape
    base = resize(lr, H, W, "cubic")
    p = m._patches(base); b = hr.ravel(); key = m._hash(base, lr.shape)
    order = np.argsort(key, kind="stable")
    ks, st = np.unique(key[order], return_index=True)
    en = np.append(st[1:], len(order))
    for k, s0, s1 in zip(ks, st, en):
        ak = p[order[s0:s1]]
        m.ata[k] += ak.T @ ak; m.atb[k] += ak.T @ b[order[s0:s1]]; m.count[k] += len(ak)


t0 = time.time()
pairs = []
for y in ys:
    for _ in range(1 if a.mode in ("x2",) else a.reps):
        lr = pair(y); pairs.append((y, lr)); add(y, lr)
m.solve(1.0)
print("filters solved", round(time.time() - t0), "s,", len(pairs), "pairs", flush=True)
# pattern table (keys at the nearest input pixel), every 3rd pair, with flips
nk = 5 ** 8 * 4
tot, cnt = np.zeros(nk), np.zeros(nk)
for y, lr in pairs[::3]:
    for fy, fx in ((1, 1), (1, -1), (-1, 1), (-1, -1)):
        v = np.ascontiguousarray(y[::fy, ::fx]); l = np.ascontiguousarray(lr[::fy, ::fx])
        k = m._lut_keys_r(l, *v.shape).ravel()
        np.add.at(tot, k, (v - m.upscale_y_r(l, *v.shape, lut=False)).ravel()); np.add.at(cnt, k, 1)
m.lut = (tot / (cnt + 60.0)).astype(np.float32)
m.save(a.out)
print("lut done", round(time.time() - t0), "s", flush=True)
if a.frames:
    for R in (1.5, 1.72, 1.957, 2.0, 2.5):
        r = []
        for f in (15, 40, 55):
            hr = np.load(f"{a.frames}/truth{f}.npy").astype(np.float64)
            lr = area_resize(hr, int(round(180 / R)), int(round(320 / R)))
            r.append((psnr(m.upscale_r(lr, 180, 320), hr), psnr(resize(lr, 180, 320, "lanczos"), hr)))
        print(json.dumps({"R": R, "cs": float(np.mean([x[0] for x in r])), "lanczos": float(np.mean([x[1] for x in r]))}), flush=True)
