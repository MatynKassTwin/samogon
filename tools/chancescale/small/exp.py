import argparse, json, time, sys, numpy as np
from variants import CS
from chancelm.upscale import downscale, resize, to_ycc

ap = argparse.ArgumentParser()
ap.add_argument("--patch", type=int, default=7); ap.add_argument("--angles", type=int, default=16)
ap.add_argument("--hash", default="out"); ap.add_argument("--blur", type=int, default=5)
ap.add_argument("--every", type=int, default=1); ap.add_argument("--lut", type=int, default=0)
ap.add_argument("--ridge", type=float, default=1.0); ap.add_argument("--name", default=None)
ap.add_argument("--save", default=None)
a = ap.parse_args()
name = a.name or f"p{a.patch}_a{a.angles}_{a.hash}{a.blur if a.hash=='low' else ''}"
psnr = lambda x, y: 10 * np.log10(255**2 / np.mean((np.clip(x, 0, 255) - y) ** 2))
tr = np.concatenate([np.load(f"gen/tr{f}.npz")["clean"][::a.every] for f in (30, 40, 60)]).astype(np.float64)
te = np.load("gen/te.npz")["clean"].astype(np.float64)
m = CS(a.patch, a.angles, 3, 3, a.hash, a.blur)
ys = [to_ycc(f)[..., 0] for f in tr]
m.calibrate(ys)
t = time.time()
for y in ys: m.add(y)
m.solve(a.ridge)
ttrain = time.time() - t
res = {"name": name, "patch": a.patch, "angles": a.angles, "hash": a.hash, "blur": a.blur, "train_frames": len(ys), "train_s": round(ttrain)}
lr_te = [downscale(f) for f in te]
res["psnr_nolut"] = float(np.mean([psnr(m.upscale(l, lut=False), f) for l, f in zip(lr_te, te)]))
if a.lut:
    t = time.time(); m.fit_lut(ys[::3]); res["lut_s"] = round(time.time() - t)
    res["psnr_lut"] = float(np.mean([psnr(m.upscale(l), f) for l, f in zip(lr_te, te)]))
for k in ["cubic", "lanczos"]:
    res["psnr_" + k] = float(np.mean([psnr(resize(l, *f.shape[:2], k), f) for l, f in zip(lr_te, te)]))
ts = []
for _ in range(3):
    t = time.time(); m.upscale(lr_te[0], lut=False); ts.append(time.time() - t)
res["np_ms_nolut"] = float(np.median(ts) * 1000)
res["model_kb_nolut"] = m.nb * a.patch**2 * 4 / 1024
res["buckets"] = m.nb
if a.lut:
    ts = []
    for _ in range(3):
        t = time.time(); m.upscale(lr_te[0]); ts.append(time.time() - t)
    res["np_ms_lut"] = float(np.median(ts) * 1000); res["model_kb_lut"] = res["model_kb_nolut"] + m.lut.size * 4 / 1024
if a.save: m.save(a.save)
print(json.dumps(res)); open("results.jsonl", "a").write(json.dumps(res) + "\n")
