"""Render the evaluation frames from the ChanceLM colour scene and cache them as .npy.

  small: truth 320x180 (2x supersampled 640x360 render), lr 160x90   (x2)
  hd   : truth 1920x1080 (from 3840x2160), lr 1280x720               (x1.5)
"""
import argparse, pathlib, sys
import numpy as np

ap = argparse.ArgumentParser()
ap.add_argument("--chancelm", required=True)
ap.add_argument("--out", required=True)
ap.add_argument("--frames", default="5,15,25,35,45,55")
ap.add_argument("--hd", action="store_true")
a = ap.parse_args()
sys.path.insert(0, a.chancelm)
from chancelm.framegen.scene_color import ColorScene, color_path
from chancelm.upscale import downscale

out = pathlib.Path(a.out); out.mkdir(parents=True, exist_ok=True)
H, W = (2160, 3840) if a.hd else (360, 640)
sc = ColorScene(h=H, w=W, seed=7)
mx, my, ang, pit, x, y = color_path(60, 20.0, seed=7)
for idx in map(int, a.frames.split(",")):
    big, _ = sc.render(x[idx], y[idx], ang[idx], idx / 20.0, hud=True, pitch=pit[idx])
    if a.hd:
        np.save(out / f"hd_truth_{idx}.npy", downscale(big, 2).astype(np.float32))
        np.save(out / f"hd_lr_{idx}.npy", downscale(big, 3).astype(np.float32))
    else:
        t = downscale(big, 2)
        np.save(out / f"sm_truth_{idx}.npy", t.astype(np.float32))
        np.save(out / f"sm_lr_{idx}.npy", downscale(t, 2).astype(np.float32))
    print("frame", idx, flush=True)
