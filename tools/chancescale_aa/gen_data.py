"""Render only the frames upscale_aa.py needs (same path/scene as scripts/framegen_cache.py):
clean = 2x2 supersampled 320x180 truth, lr = aliased 160x90 render (one ray per pixel). Output data/aa_<name>.npz"""
import sys, time
from multiprocessing import Pool
import numpy as np
sys.path.insert(0, "chancelm/src")
from chancelm.framegen.scene_color import ColorScene, color_path

FPS = {"train": (30, 3, 3), "test": (20, 7, 10)}  # fps, seed, step
SECONDS = 20

def job(args):
    name, i, x, y, ang, pitch, t = args
    global sc_hi, sc_lo
    try: sc_hi
    except NameError:
        fps, seed, _ = FPS[name]
        sc_hi, sc_lo = ColorScene(h=360, w=640), ColorScene(h=90, w=160)
    hi = sc_hi.render(x, y, ang, t, hud=False, pitch=pitch)[0]
    hi = hi.reshape(180, 2, 320, 2, 3).mean((1, 3))
    lo = sc_lo.render(x, y, ang, t, hud=False, pitch=pitch)[0]
    return np.clip(hi, 0, 255).astype(np.uint8), np.clip(lo, 0, 255).astype(np.uint8)

if __name__ == "__main__":
    for name, (fps, seed, step) in FPS.items():
        n = fps * SECONDS
        mx, my, ang, pitch, xs, ys = color_path(n, fps, seed=seed)
        idx = list(range(0, n, step))
        jobs = [(name, i, xs[i], ys[i], ang[i], pitch[i], i / float(fps)) for i in idx]
        t0 = time.time()
        with Pool(11, initializer=None) as p:
            res = p.map(job, jobs, chunksize=4)
        np.savez(f"data/aa_{name}.npz", clean=np.stack([r[0] for r in res]), lr=np.stack([r[1] for r in res]), idx=np.array(idx))
        print(name, len(idx), "frames", round(time.time() - t0), "s")
