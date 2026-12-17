"""Train the small mixed-ratio model.
usage: train_fr.py <ChanceLM src> <gen dir (tr30/40/60.npz)> <out.npz> [--lo 1.3 --hi 2.7 --reps 3 --edges mixed|<npz> --seed 1]
Pairs: for every training frame `reps` random ratios R in [lo, hi] (input = exact area average of the luma to
round(H/R) x round(W/R)); the per-axis ratios then differ slightly like the engine's 16-grid sizes.
Strength edges: 'mixed' = terciles of the gradient magnitude of the LR pairs (pooled over the draws), or the edges of the given npz."""
import argparse
import pathlib
import sys
import time

import numpy as np

ap = argparse.ArgumentParser()
ap.add_argument("chancelm"); ap.add_argument("gen"); ap.add_argument("out")
ap.add_argument("--lo", type=float, default=1.3); ap.add_argument("--hi", type=float, default=2.7)
ap.add_argument("--reps", type=int, default=3); ap.add_argument("--edges", default="mixed")
ap.add_argument("--seed", type=int, default=1); ap.add_argument("--ridge", type=float, default=1.0)
ap.add_argument("--lut-every", type=int, default=3)
a = ap.parse_args()
sys.path.insert(0, a.chancelm); sys.path.insert(0, str(pathlib.Path(__file__).parent)); sys.path.insert(0, str(pathlib.Path(__file__).parents[1] / "ratio"))
from chancelm.upscale import to_ycc  # noqa: E402
from frmodel import FR  # noqa: E402
from sizes import area_resize  # noqa: E402

rng = np.random.default_rng(a.seed)
tr = np.concatenate([np.load(f"{a.gen}/tr{f}.npz")["clean"] for f in (30, 40, 60)]).astype(np.float64)
ys = [to_ycc(f)[..., 0] for f in tr]
m = FR(); m.r_lo, m.r_hi = a.lo, a.hi
t0 = time.time()
pairs = []
for y in ys:
    H, W = y.shape
    for _ in range(a.reps):
        R = rng.uniform(a.lo, a.hi)
        pairs.append((y, area_resize(y, int(round(H / R)), int(round(W / R)))))
if a.edges == "mixed":
    g = []
    for y, lr in pairs[:: max(1, len(pairs) // 30)]:
        gy, gx = np.gradient(lr); g.append(np.hypot(gx, gy).ravel())
    m.str_edges = np.quantile(np.concatenate(g), np.arange(1, m.ns) / m.ns)
else:
    d = np.load(a.edges); m.str_edges, m.coh_edges = d["str_edges"], d["coh_edges"]
print("edges", m.str_edges, m.coh_edges, flush=True)
for y, lr in pairs:
    m.add_r(y, lr)
m.solve(a.ridge)
print("filters", round(time.time() - t0), "s,", len(pairs), "pairs", flush=True)
m.fit_lut_r(pairs[:: a.lut_every])
m.save(a.out)
print("lut done", round(time.time() - t0), "s ->", a.out, flush=True)
