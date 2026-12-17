"""Render frames of the ChanceLM colour scene for the 1.5x experiment.

For every frame one master picture M is rendered at 3840x2160 (one ray per pixel). Then
    truth = 2x2 box average of M  -> 1920x1080   (what a 1080p game would show, supersampled)
    input = 3x3 box average of M  -> 1280x720    (the same view rendered at 720p, box filtered)
both rounded to uint8. Both are box filters of the same continuous picture, so the pair is a clean 1.5x pair.
With --small the master is 1920x1080 and the pair is 960x540 / 640x360 (faster, but the textures look
magnified differently, so the models are trained and tested at the full size by default).

    python gen_data.py --chancelm <ChanceLM copy>/src --out DIR --name train --path-seed 3 --scene-seed 0 --n 32
"""

import argparse
import multiprocessing as mp
import pathlib
import sys

import numpy as np


def box(img: np.ndarray, s: int) -> np.ndarray:
    h, w = img.shape[0] // s * s, img.shape[1] // s * s
    return img[:h, :w].reshape(h // s, s, w // s, s, 3).mean((1, 3))


def work(job):
    chancelm, scene_seed, path_seed, idx, n_path, fps, small = job
    sys.path.insert(0, chancelm)
    from chancelm.framegen.scene_color import ColorScene, color_path

    H, W = (1080, 1920) if small else (2160, 3840)
    sc = ColorScene(h=H, w=W, seed=scene_seed)
    mx, my, ang, pitch, xs, ys = color_path(n_path, fps, seed=path_seed)
    img, _ = sc.render(xs[idx], ys[idx], ang[idx], idx / fps, hud=False, pitch=pitch[idx])
    tr = np.rint(np.clip(box(img, 2), 0, 255)).astype(np.uint8)
    lr = np.rint(np.clip(box(img, 3), 0, 255)).astype(np.uint8)
    return idx, tr, lr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--name", required=True)
    ap.add_argument("--path-seed", type=int, default=3)
    ap.add_argument("--scene-seed", type=int, default=0)
    ap.add_argument("--n", type=int, default=32, help="frames, evenly spaced along a 20 s path at 40 fps")
    ap.add_argument("--small", action="store_true")
    ap.add_argument("--procs", type=int, default=5)
    a = ap.parse_args()
    n_path, fps = 800, 40
    idxs = np.linspace(8, n_path - 8, a.n).astype(int)
    jobs = [(a.chancelm, a.scene_seed, a.path_seed, int(i), n_path, fps, a.small) for i in idxs]
    with mp.Pool(a.procs) as p:
        res = p.map(work, jobs, chunksize=1)
    res.sort(key=lambda r: r[0])
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    np.savez(out / f"{a.name}.npz", truth=np.stack([r[1] for r in res]), low=np.stack([r[2] for r in res]), idx=idxs)
    print("saved", len(res), "frames", res[0][1].shape, res[0][2].shape)


if __name__ == "__main__":
    main()
