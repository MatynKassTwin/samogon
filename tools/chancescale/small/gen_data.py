"""Render clean frames (no HUD) with ColorScene, ss=2 -> 320x180 truth. usage: gen_data.py seed fps seconds out"""
import sys, time, numpy as np
from chancelm.framegen.scene_color import ColorScene, color_path
seed, fps, sec, out = int(sys.argv[1]), int(sys.argv[2]), float(sys.argv[3]), sys.argv[4]
step = int(sys.argv[5]) if len(sys.argv) > 5 else 1
ss = 2
sc = ColorScene(h=180*ss, w=320*ss, seed=seed)
n = int(fps*sec)
mx, my, ang, pitch, xs, ys = color_path(n, fps, seed=seed)
fr = []; t0 = time.time()
for i in range(0, n, step):
    img, _ = sc.render(xs[i], ys[i], ang[i], i/fps, hud=False, pitch=pitch[i])
    fr.append(np.clip(img.reshape(180, ss, 320, ss, 3).mean((1, 3)), 0, 255).astype(np.uint8))
np.savez(out, clean=np.stack(fr))
print(out, len(fr), f"{time.time()-t0:.1f}s")
