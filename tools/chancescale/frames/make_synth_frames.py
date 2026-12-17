"""Make synthetic test PNG frames (ChanceLM scene) to try the frame tools without real captures.
    python make_synth_frames.py <ChanceLM checkout> <out_dir> [--n 24] [--w 1280] [--h 720] [--seed 7]
Each frame is rendered at 2x size and box-downscaled to w x h (anti-aliased truth), like a clean capture."""
import argparse, pathlib, sys
import numpy as np
import pngio

ap = argparse.ArgumentParser()
ap.add_argument("chancelm"); ap.add_argument("out")
ap.add_argument("--n", type=int, default=24); ap.add_argument("--w", type=int, default=1280)
ap.add_argument("--h", type=int, default=720); ap.add_argument("--seed", type=int, default=7)
a = ap.parse_args()
sys.path.insert(0, str(pathlib.Path(a.chancelm) / "src"))
from chancelm.framegen.scene_color import ColorScene, color_path
from chancelm.upscale import downscale

out = pathlib.Path(a.out); out.mkdir(parents=True, exist_ok=True)
mx, my, ang, pit, x, y = color_path(60, 20.0, seed=a.seed)
sc = ColorScene(h=2 * a.h, w=2 * a.w, seed=a.seed)
idxs = np.linspace(0, 59, a.n).round().astype(int)
for k, i in enumerate(idxs):
    big, _ = sc.render(x[i], y[i], ang[i], i / 20.0, hud=True, pitch=pit[i])
    t = np.clip(np.rint(downscale(big, 2)), 0, 255).astype(np.uint8)
    pngio.imsave(out / f"frame_{k:04d}.png", t)
print("wrote", len(idxs), "frames to", out)
