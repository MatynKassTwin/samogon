"""Adapted scripts/upscale_aa.py: train ChanceScale on aliased 160x90 -> 2x2-supersampled 320x180, same recipe and
seeds as the lab (train color_30_s3 every 3rd frame = 200 frames, test color_20_s7 every 10th = 40 frames).
Writes data/upscale_aa.npz and out/aa_table.md."""
import sys, time
import numpy as np
sys.path.insert(0, "chancelm/src")
from chancelm.upscale import ChanceScale, downscale, resize, to_ycc

def psnr(x, y): return 10 * np.log10(255**2 / np.mean((np.clip(x, 0, 255) - y) ** 2))
Y = lambda a: to_ycc(a)[..., 0]
tr, te = np.load("data/aa_train.npz"), np.load("data/aa_test.npz")
trh, trl = [a.astype(np.float64) for a in tr["clean"]], [a.astype(np.float64) for a in tr["lr"]]
teh, tel = [a.astype(np.float64) for a in te["clean"]], [a.astype(np.float64) for a in te["lr"]]
print("train", len(trh), "test", len(teh))
r = {}
r["lanczos(aliased)"] = np.mean([psnr(resize(l, 180, 320, "lanczos"), h) for h, l in zip(teh, tel)])
r["lanczos(box, ideal input)"] = np.mean([psnr(resize(downscale(h), 180, 320, "lanczos"), h) for h in teh])
g = ChanceScale.load(sys.argv[1] if len(sys.argv) > 1 else "chancelm/tools/framegen/chancescale_game.npz")
r["chance game model (box-trained), given aliased"] = np.mean([psnr(g.upscale(l), h) for h, l in zip(teh, tel)])
t0 = time.time()
m = ChanceScale(2, 7, 16, 5, 3)
m.calibrate([Y(h) for h in trh])
for h, l in zip(trh, trl): m.add(Y(h), Y(l))
m.solve()
print("train", round(time.time() - t0), "s")
r["chance-AA filters"] = np.mean([psnr(m.upscale(l), h) for h, l in zip(teh, tel)])
m.fit_lut([Y(h) for h in trh], lr_ys=[Y(l) for l in trl])
r["chance-AA filters+table"] = np.mean([psnr(m.upscale(l), h) for h, l in zip(teh, tel)])
print("str edges", m.str_edges, "coh", m.coh_edges)
import os; os.makedirs("out", exist_ok=True)
with open("out/aa_table.md", "w") as f:
    f.write("| method | dB (40 held-out frames, seed 7) |\n|---|---|\n")
    for k, v in r.items(): f.write(f"| {k} | {v:.2f} |\n")
for k, v in r.items(): print(f"| {k} | {v:.2f} dB |")
m.save("data/upscale_aa.npz")
