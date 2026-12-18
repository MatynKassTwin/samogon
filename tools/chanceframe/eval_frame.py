"""Prediction error of the past-only frame generator against the true next frame, per sequence and per failure mode.

    python tools/chanceframe/eval_frame.py --chancelm <ChanceLM>/src --scenes a.npz,b.npz [--methods base,new] [--turn real|oracle]

Every second tick is a real frame (P = i-2, C = i); the target is tick i+1. Baselines: repeat C, blend 0.5 (P + C).
Numbers: PSNR (dB), SSIM (7x7 box window, luma), mean abs error 0-255, and mean abs error inside the interface /
on strong edges / in the fastest-moving 10 % of pixels.
"""

import argparse
import pathlib
import sys

import numpy as np


def box(a, k):
    p = k // 2
    a = np.pad(a, p, mode="edge")
    c = np.cumsum(np.cumsum(np.pad(a, ((1, 0), (1, 0))), 0), 1)
    return (c[k:, k:] - c[:-k, k:] - c[k:, :-k] + c[:-k, :-k]) / (k * k)


def ssim(a, b, k=7):
    a = a @ [0.299, 0.587, 0.114]; b = b @ [0.299, 0.587, 0.114]  # noqa: E702
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    ma, mb = box(a, k), box(b, k)
    va, vb, cab = box(a * a, k) - ma**2, box(b * b, k) - mb**2, box(a * b, k) - ma * mb
    return float((((2 * ma * mb + c1) * (2 * cab + c2)) / ((ma**2 + mb**2 + c1) * (va + vb + c2))).mean())


def psnr(a, b):
    return float(10 * np.log10(255.0**2 / max(((a - b) ** 2).mean(), 1e-9)))


def edges(img):
    l = img @ [0.299, 0.587, 0.114]
    g = np.abs(np.diff(l, axis=0, prepend=l[:1])) + np.abs(np.diff(l, axis=1, prepend=l[:, :1]))
    return g >= np.quantile(g, 0.9)


def predictors(flow, names, focal):
    out = {}
    for n in names:
        if n == "repeat":
            out[n] = lambda P, C, m, tp, tn: C
        elif n == "blend":
            out[n] = lambda P, C, m, tp, tn: 0.5 * (P + C)
        elif n == "base":
            out[n] = lambda P, C, m, tp, tn: flow.predict_pixels(P, C, 0.5, flow.camera(focal, *tp), None, m, turn_next=tn, focal=focal)
        else:  # variants from improve.py
            import improve
            out[n] = improve.make(n, flow, focal)
    return out


def run(flow, scene, names, turn, ticks=None):
    z = np.load(scene)
    F = z["frames"].astype(np.float64)
    clean = z["clean"].astype(np.float64)
    mx, pitch, focal = z["mx"], z["pitch"], float(z["focal"])
    hor = focal * np.tan(pitch)
    n, h, w, _ = F.shape
    pred = predictors(flow, names, focal)
    hm = flow.HudMask((h, w))
    hud_true = np.abs(F - clean).max(-1) > 2
    rows = {k: [] for k in names}
    for i in range(2, n - 1, 2):
        moved = abs(mx[i - 1] + mx[i]) * focal + abs(hor[i] - hor[i - 2])
        m = hm.update(F[i - 2], F[i], moved)
        tp = (mx[i - 1] + mx[i], hor[i] - hor[i - 2])
        tn = (mx[i + 1], hor[i + 1] - hor[i]) if turn == "oracle" else (mx[i], hor[i] - hor[i - 1])
        t = F[i + 1]
        fast = np.abs(F[i] - F[i - 2]).sum(-1)
        fast = fast >= np.quantile(fast, 0.9)
        ed = edges(t) if i >= (ticks or 6) else None
        for k, f in pred.items():
            o = np.clip(f(F[i - 2], F[i], m, tp, tn), 0, 255)
            if i < (ticks or 6):
                continue
            e = np.abs(o - t).mean(-1)
            rows[k].append((e.mean(), psnr(o, t), ssim(o, t), e[hud_true[i + 1]].mean() if hud_true[i + 1].any() else 0, e[ed].mean(), e[fast].mean(), abs(tn[0]) * focal + abs(tn[1])))
    return {k: np.array(v) for k, v in rows.items()}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True)
    ap.add_argument("--scenes", nargs="+", required=True)
    ap.add_argument("--methods", default="repeat,blend,base")
    ap.add_argument("--turn", default="real", choices=["real", "oracle"])
    ap.add_argument("--start", type=int, default=6)
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
    from chancelm.framegen import flow

    names = a.methods.split(",")
    allr = {k: [] for k in names}
    print("turn:", a.turn, "| columns: MAE  PSNR  SSIM  | MAE on interface / strong edges / fastest 10%")
    for s in a.scenes:
        r = run(flow, s, names, a.turn, a.start)
        print(pathlib.Path(s).name)
        for k, v in r.items():
            allr[k].append(v)
            m = v.mean(0)
            print(f"  {k:8s} MAE {m[0]:6.3f}  PSNR {m[1]:6.2f}  SSIM {m[2]:.4f} | hud {m[3]:6.2f} edge {m[4]:6.2f} fast {m[5]:6.2f}")
    print("ALL")
    for k, v in allr.items():
        m = np.concatenate(v).mean(0)
        print(f"  {k:8s} MAE {m[0]:6.3f}  PSNR {m[1]:6.2f}  SSIM {m[2]:.4f} | hud {m[3]:6.2f} edge {m[4]:6.2f} fast {m[5]:6.2f}")
    # by turn speed (pixels per tick of the next turn), worst ticks
    for k, v in allr.items():
        v = np.concatenate(v)
        sp = v[:, 6]
        q = np.quantile(sp, [0.5])[0]
        print(f"  {k:8s} slow-turn MAE {v[sp<=q,0].mean():.3f}  fast-turn MAE {v[sp>q,0].mean():.3f}")


if __name__ == "__main__":
    main()
