"""Zoomed crop comparison: truth | bicubic | Lanczos-3 | FSR 1 | ChanceScale. Picks the crop where bicubic is worst."""
import sys, numpy as np
from PIL import Image, ImageDraw
work, out = sys.argv[1], sys.argv[2]
rows = []
for track, idx, cw, ch, k in (("sm", 15, 64, 36, 4), ("hd", 15, 120, 68, 2)):
    o = np.load(f"{work}/{track}_out_{idx}.npy").astype(np.float64)  # bicubic, lanczos3, easu, fsr1, chancescale
    t = np.load(f"{work}/{track}_truth_{idx}.npy").astype(np.float64)
    e = np.abs(np.clip(o[0], 0, 255) - t).mean(2)
    H, W = e.shape; best = (-1, 0, 0)
    for y in range(0, H - ch, 4):
        for x in range(0, W - cw, 4):
            s = e[y:y + ch, x:x + cw].sum()
            if s > best[0]: best = (s, y, x)
    _, y, x = best
    panels = [t] + [o[i] for i in (0, 1, 3, 4)]
    names = ["truth", "bicubic", "lanczos3", "FSR 1", "ChanceScale"]
    ims = []
    for n, p in zip(names, panels):
        c = np.clip(p[y:y + ch, x:x + cw], 0, 255).astype(np.uint8)
        im = Image.fromarray(c).resize((cw * k, ch * k), Image.NEAREST)
        ImageDraw.Draw(im).text((3, 2), n, fill=(255, 255, 0)); ims.append(np.array(im))
    rows.append(np.concatenate(ims, 1))
w = max(r.shape[1] for r in rows)
rows = [np.pad(r, ((0, 0), (0, w - r.shape[1]), (0, 0))) for r in rows]
Image.fromarray(np.concatenate(rows, 0)).save(out, optimize=True)
