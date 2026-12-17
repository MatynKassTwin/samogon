"""Train a ChanceScale x2 model (numpy, no GPU) from full-resolution PNG frames.

    python train_on_frames.py <frames_dir> --out model.npz [--input-mode box|aliased] [--every N]
        [--holdout 5] [--crops 6] [--crop-size 256] [--lut-crops 150] [--max-minutes 0]

Method = ChanceLM scripts/upscale_lab.py (calibrate, add, solve, fit_lut), on CROPS so that memory and time stay
small: a 1080p frame has 2M output pixels and a 7x7 patch matrix of 2M x 49 float64 (about 800 MB, 3x with
copies), a 256x256 crop needs 26 MB. Per frame `--crops` crops are taken from a grid of tiles with probability
proportional to edge energy + a floor (flat sky is not useful), so the filters see the edges that matter.
Crops are cut from the truth at even positions; the low-res input is made from the crop itself
(box: 2x2 average; aliased: every second pixel). Edge effect: the cubic base inside a crop uses replicated
borders, so the outer 3 pixels differ a little from a full frame; negligible against 65k pixels.

--input-mode aliased: low-res = nearest subsample of the truth. LIMITS: it is only a model of an aliased
render. A real low-res render of the game has its own jitter, texture filtering and shader aliasing that a subsample
of a full-res capture does not have; for a faithful aliased model record the game at both resolutions (same camera)
and ask for a paired mode (not implemented). Use box for a first model.

Hold-out: every --holdout-th frame (sorted by name; frames next to each other look alike, so whole frames are
held out, not crops). Held-out numbers are on up to 8 fixed-seed crops per held-out frame (384x384 truth),
model vs Lanczos-3 on the same crops. Use eval_frames.py for full frames and the GPU."""
import argparse, time
import numpy as np

import common as C
from chancelm_upscale import ChanceScale, downscale, to_ycc

ap = argparse.ArgumentParser()
ap.add_argument("frames"); ap.add_argument("--out", required=True)
ap.add_argument("--input-mode", default="box", choices=["box", "aliased"])
ap.add_argument("--every", type=int, default=1, help="use every N-th frame")
ap.add_argument("--holdout", type=int, default=5, help="every N-th (of the used) frame is held out; 0 = none")
ap.add_argument("--crops", type=int, default=6, help="training crops per frame")
ap.add_argument("--crop-size", type=int, default=256, help="truth crop side (even)")
ap.add_argument("--lut-crops", type=int, default=150, help="crops used for the pattern table (it is the slowest step)")
ap.add_argument("--patch", type=int, default=7); ap.add_argument("--angles", type=int, default=16)
ap.add_argument("--ridge", type=float, default=1.0); ap.add_argument("--seed", type=int, default=0)
a = ap.parse_args()
rng = np.random.default_rng(a.seed)
S = a.crop_size


def lr_of(y):  # y: (h, w) luma crop -> low-res luma input
    return downscale(y, 2) if a.input_mode == "box" else y[::2, ::2]


def pick(t, k):
    """k crop corners (even) by edge energy on a tile grid, at most one per tile."""
    h, w = t.shape[:2]
    ny, nx = max(h // S, 1), max(w // S, 1)
    gy, gx = np.gradient(C.luma(t))
    g = np.hypot(gx, gy)[: ny * S, : nx * S].reshape(ny, S, nx, S).mean((1, 3)).ravel()
    p = g + 0.2 * g.mean() + 1e-6
    tiles = rng.choice(ny * nx, size=min(k, ny * nx), replace=False, p=p / p.sum())
    out = []
    for ti in tiles:
        y0, x0 = (ti // nx) * S, (ti % nx) * S
        y0 = min(y0 + int(rng.integers(0, max(h - ny * S, 0) + 1)) // 2 * 2, h - S)
        x0 = min(x0 + int(rng.integers(0, max(w - nx * S, 0) + 1)) // 2 * 2, w - S)
        out.append((y0, x0))
    return out


files = C.list_frames(a.frames, a.every)
assert len(files) >= 2, "need at least 2 PNG frames"
hold = [f for i, f in enumerate(files) if a.holdout and i % a.holdout == a.holdout - 1]
train = [f for f in files if f not in hold]
print(f"{len(files)} frames: {len(train)} train, {len(hold)} held out; input mode {a.input_mode}")
t_all = time.time()
crops_y, lr_y, crops_rgb_hold = [], [], []
t0 = time.time()
for f in train:
    t = C.load_png(f)
    if min(t.shape[:2]) < S:
        print("skip (smaller than the crop):", f.name); continue
    for y0, x0 in pick(t, a.crops):
        y = C.luma(t[y0 : y0 + S, x0 : x0 + S]); crops_y.append(y); lr_y.append(lr_of(y))
t_load = time.time() - t0
print(f"{len(crops_y)} training crops of {S}x{S} ({t_load:.0f} s for reading frames)")
m = ChanceScale(2, a.patch, a.angles, 5, 3)  # same layout as the shipped models (5 strength buckets, 3 coherence)
m.calibrate(crops_y, lr_y if a.input_mode == "aliased" else None)
t0 = time.time()
for y, l in zip(crops_y, lr_y):
    m.add(y, None if a.input_mode == "box" else l)
t_add = (time.time() - t0) / len(crops_y)
m.solve(a.ridge)
print(f"counted: {t_add:.2f} s per crop; buckets with data {int((m.count > 0).sum())}/{m.nb}")
m.lut = None
li = np.linspace(0, len(crops_y) - 1, min(a.lut_crops, len(crops_y))).astype(int)
t0 = time.time()
# flips (mirrored copies) are valid for box input only: a mirrored aliased subsample is a different phase
m.fit_lut([crops_y[i] for i in li], flips=a.input_mode == "box", lr_ys=[lr_y[i] for i in li])
t_lut = (time.time() - t0) / len(li)
print(f"pattern table: {t_lut:.2f} s per crop (x4 flips) on {len(li)} crops")
m.save(a.out); print("saved", a.out)

# held-out check
if hold:
    res = {"lanczos": [], "filters only": [], "chancescale": []}
    for f in hold:
        t = C.load_png(f); h, w = t.shape[:2]; S2 = min(384, h // 2 * 2, w // 2 * 2)
        for _ in range(8):
            y0, x0 = int(rng.integers(0, h - S2 + 1)) // 2 * 2, int(rng.integers(0, w - S2 + 1)) // 2 * 2
            tc = t[y0 : y0 + S2, x0 : x0 + S2]
            lr = np.clip(np.rint(C.make_lr(tc, 2.0, a.input_mode)), 0, 255)
            res["lanczos"].append(C.psnr(C.lanczos(lr, S2, S2), tc))
            lut, m.lut = m.lut, None; res["filters only"].append(C.psnr(m.upscale(lr), tc)); m.lut = lut
            res["chancescale"].append(C.psnr(m.upscale(lr), tc))
    print(f"held-out ({len(hold)} frames, {len(res['lanczos'])} crops of {S2}x{S2}), mean PSNR dB:")
    for k, v in res.items():
        print(f"  {k:13s} {np.mean(v):.2f}")
    print(f"  chancescale minus lanczos: {np.mean(res['chancescale']) - np.mean(res['lanczos']):+.2f} dB")
nfr, nc = 100, a.crops
print(f"estimate for 100 frames of 1920x1080 ({nfr * nc} crops): count {t_add * nfr * nc / 60:.1f} min, "
      f"table {t_lut * min(a.lut_crops, nfr * nc) / 60:.1f} min, plus reading PNGs ~{t_load / max(len(train), 1) * nfr / 60:.1f} min "
      f"(this machine, 1 core numpy); peak memory ~ {S * S * a.patch**2 * 8 * 3 / 1e6 + a.angles * 3 * 3 * 4 * 4 * a.patch ** 4 * 8 / 1e6 + 1920 * 1080 * 3 * 8 * 2 / 1e6:.0f} MB")
print(f"total {time.time() - t_all:.0f} s")
