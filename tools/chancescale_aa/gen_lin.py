"""Same frames as gen_data.py, but the 2x2 supersample is averaged in LINEAR light (decode each sample, average, keep linear)."""
import sys, time
from multiprocessing import Pool
import numpy as np
sys.path.insert(0, "chancelm/src")
from chancelm.framegen.scene_color import ColorScene, color_path
from gen_data import FPS, SECONDS
from lib import srgb_dec

def job(args):
    name, i, x, y, ang, pitch, t = args
    global sc_hi
    try: sc_hi
    except NameError: sc_hi = ColorScene(h=360, w=640)
    hi = srgb_dec(sc_hi.render(x, y, ang, t, hud=False, pitch=pitch)[0])
    return hi.reshape(180, 2, 320, 2, 3).mean((1, 3)).astype(np.float32)

if __name__ == "__main__":
    for name, (fps, seed, step) in FPS.items():
        n = fps * SECONDS
        mx, my, ang, pitch, xs, ys = color_path(n, fps, seed=seed)
        jobs = [(name, i, xs[i], ys[i], ang[i], pitch[i], i / float(fps)) for i in range(0, n, step)]
        with Pool(11) as p: res = p.map(job, jobs, chunksize=4)
        np.savez(f"data/lin_{name}.npz", truth_lin=np.stack(res)); print(name, len(res))
