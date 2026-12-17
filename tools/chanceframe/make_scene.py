"""Render a short run of ChanceLM's colour test scene (ColorScene, color_path) at 40 ticks per second, 2x
supersampled, and keep it in an .npz: frames with the interface, frames without, the mouse turns and the
camera. Every second tick is a "real" frame (20 fps); the ticks between are the truth to predict.

    python tools/chanceframe/make_scene.py --chancelm <ChanceLM>/src --out scene.npz [--ticks 60] [--seed 3]
                                           [--h 180 --w 320]

The ChanceLM repository is private and not part of this repository; the .npz is not kept in git.
"""

import argparse
import pathlib
import sys
import time

import numpy as np


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--ticks", type=int, default=60)
    ap.add_argument("--fps", type=int, default=40)
    ap.add_argument("--seed", type=int, default=3)
    ap.add_argument("--h", type=int, default=180)
    ap.add_argument("--w", type=int, default=320)
    ap.add_argument("--ss", type=int, default=2)
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    from chancelm.framegen.art_sprites import hud_overlay
    from chancelm.framegen.scene_color import ColorScene, color_path

    h, w, ss = a.h, a.w, a.ss
    sc = ColorScene(h=h * ss, w=w * ss)  # same scene object as scripts/framegen_cache.py (seed default 0)
    hud_rgb, hud_a = hud_overlay(h, w)
    mx, my, ang, pitch, xs, ys = color_path(a.ticks, a.fps, seed=a.seed)
    frames, clean = [], []
    t0 = time.perf_counter()
    for i in range(a.ticks):
        img0, _ = sc.render(xs[i], ys[i], ang[i], i / a.fps, hud=False, pitch=pitch[i])
        img0 = img0.reshape(h, ss, w, ss, 3).mean((1, 3))
        img = img0 * (1 - hud_a[..., None]) + hud_rgb * hud_a[..., None]
        frames.append(np.clip(img, 0, 255).astype(np.uint8))
        clean.append(np.clip(img0, 0, 255).astype(np.uint8))
        if i == 0:
            print(f"first tick {time.perf_counter() - t0:.1f} s", flush=True)
    pathlib.Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    np.savez(a.out, frames=np.stack(frames), clean=np.stack(clean), mx=mx, my=my, ang=ang, pitch=pitch,
             x=xs, y=ys, focal=sc.focal / ss, fps=a.fps)
    print(f"saved {a.ticks} ticks, {time.perf_counter() - t0:.0f} s, focal {sc.focal / ss:.2f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
