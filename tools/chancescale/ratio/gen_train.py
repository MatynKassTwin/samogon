"""Render clean 320x180 frames (ss 2, no HUD). usage: gen_train.py <ChanceLM src> seed fps seconds step out.npz"""
import sys, time, numpy as np
sys.path.insert(0, sys.argv[1])
from chancelm.framegen.scene_color import ColorScene, color_path
seed, fps, sec, step, out = int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4]), int(sys.argv[5]), sys.argv[6]
sc = ColorScene(h=360, w=640, seed=seed)
n = int(fps * sec)
mx, my, ang, pit, xs, ys = color_path(n, fps, seed=seed)
fr = []
for i in range(0, n, step):
    img, _ = sc.render(xs[i], ys[i], ang[i], i / fps, hud=False, pitch=pit[i])
    fr.append(np.clip(img.reshape(180, 2, 320, 2, 3).mean((1, 3)), 0, 255).astype(np.uint8))
np.savez(out, clean=np.stack(fr)); print(out, len(fr))
