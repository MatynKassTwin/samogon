"""Train ChanceScale15 on data/train.npz (see gen_data.py) and compare on the held-out sets.

    python train_eval.py --chancelm <ChanceLM copy>/src --data DIR --model-out FILE [--game-model chancescale_game.npz]

Compared on each test frame (1280x720 input, 1920x1080 truth), PSNR in dB over RGB, 0..255:
    cubic, Lanczos-3                   : plain 720 -> 1080 resize
    ChanceScale x2 + Lanczos-3 down    : the current approach (720 -> 1440 with the shipped model, then a
                                         low-pass Lanczos-3 resize to 1080)
    direct 1.5, filters only / +table  : the new model
"""

import argparse
import json
import sys
import time

import numpy as np


def lanczos_axis(img: np.ndarray, n_out: int, axis: int, a: int = 3) -> np.ndarray:
    """Lanczos resize along one axis; the kernel is stretched when shrinking (proper low-pass)."""
    n_in = img.shape[axis]
    scale = n_in / n_out
    stretch = max(1.0, scale)
    src = (np.arange(n_out) + 0.5) * scale - 0.5
    rad = int(np.ceil(a * stretch))
    base = np.floor(src).astype(int)
    taps = np.arange(-rad + 1, rad + 1)
    idx = base[:, None] + taps[None, :]
    x = np.abs(src[:, None] - idx) / stretch
    wts = np.where(x < a, np.sinc(x) * np.sinc(x / a), 0.0)
    wts /= wts.sum(1, keepdims=True)
    idx = np.clip(idx, 0, n_in - 1)
    moved = np.moveaxis(img, axis, 0)
    return np.moveaxis(np.einsum("ok,ok...->o...", wts, moved[idx]), 0, axis)


def lanczos(img: np.ndarray, h: int, w: int) -> np.ndarray:
    return lanczos_axis(lanczos_axis(img.astype(np.float64), h, 0), w, 1)


def psnr(x: np.ndarray, y: np.ndarray) -> float:
    return 10 * np.log10(255**2 / np.mean((np.clip(x, 0, 255) - y) ** 2))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True)
    ap.add_argument("--data", required=True)
    ap.add_argument("--model-out", required=True)
    ap.add_argument("--game-model", default=None)
    ap.add_argument("--sets", default="evalA,evalB")
    ap.add_argument("--train-name", default="train", help="comma separated list of data files")
    ap.add_argument("--skip-train", action="store_true")
    ap.add_argument("--strengths", type=int, default=5)
    ap.add_argument("--ridge", type=float, default=1.0)
    ap.add_argument("--json", default=None)
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    sys.path.insert(0, __file__.rsplit("train_eval.py", 1)[0])
    from chancescale15 import ChanceScale15
    from chancelm.upscale import ChanceScale, resize, to_ycc

    Y = lambda f: to_ycc(f.astype(np.float64))[..., 0]  # noqa: E731
    if a.skip_train:
        m = ChanceScale15.load(a.model_out)
    else:
        hr, lo = [], []
        for nm in a.train_name.split(","):
            z = np.load(f"{a.data}/{nm}.npz")
            hr += [Y(f) for f in z["truth"]]
            lo += [Y(f) for f in z["low"]]
        m = ChanceScale15(7, 16, a.strengths, 3)
        m.calibrate(lo)
        print("strength edges", m.str_edges)
        t = time.time()
        for i, (h, l) in enumerate(zip(hr, lo)):
            m.add(h, l)
            print(f"  added {i + 1}/{len(hr)}  {time.time() - t:.0f}s", flush=True)
        m.solve(a.ridge)
        print(f"filters solved; buckets with data {np.sum(m.count > 98)}/{m.nb}  {time.time() - t:.0f}s", flush=True)
        m.lut = None
        m.fit_lut(hr, lo)
        print(f"table fitted, entries seen {np.count_nonzero(m.lut)}/{m.lut.size}  {time.time() - t:.0f}s", flush=True)
        m.save(a.model_out)

    game = ChanceScale.load(a.game_model) if a.game_model else None
    results = {}
    for name in a.sets.split(","):
        z = np.load(f"{a.data}/{name}.npz")
        rows = {k: [] for k in ["cubic 720->1080", "Lanczos-3 720->1080", "ChanceScale x2 + Lanczos down", "direct 1.5 filters only", "direct 1.5 + table"]}
        for tr, lr in zip(z["truth"], z["low"]):
            tr = tr.astype(np.float64)
            H, W = tr.shape[:2]
            lr = lr.astype(np.float64)
            rows["cubic 720->1080"].append(psnr(resize(lr, H, W, "cubic"), tr))
            rows["Lanczos-3 720->1080"].append(psnr(lanczos(lr, H, W), tr))
            if game is not None:
                rows["ChanceScale x2 + Lanczos down"].append(psnr(lanczos(game.upscale(lr), H, W), tr))
            rows["direct 1.5 filters only"].append(psnr(m.upscale(lr, lut=False), tr))
            rows["direct 1.5 + table"].append(psnr(m.upscale(lr), tr))
            print(name, {k: round(v[-1], 2) for k, v in rows.items() if v}, flush=True)
        results[name] = {k: float(np.mean(v)) for k, v in rows.items() if v}
        print(f"== {name}: {len(z['truth'])} frames")
        for k, v in results[name].items():
            print(f"| {k} | {v:.2f} dB |")
    if a.json:
        json.dump(results, open(a.json, "w"), indent=1)


if __name__ == "__main__":
    main()
