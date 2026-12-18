"""ChanceFrame HLSL against the numpy reference, on ChanceLM's colour scene at 20 fps (predicting the half-step frame).

    python tools/chanceframe/test_gpu.py --chancelm <ChanceLM>/src --scene scene.npz --dxc <dxc.exe> [--bench 20]

Gate: mean abs difference GPU vs flow.predict_pixels < THRESH (0.30 / 255 per pixel, all channels), and the
interface mask equal up to 0.5 % of the pixels (a brightness difference of exactly the tolerance can flip in float32). Also prints the error against the true frame for GPU, numpy and "repeat the last frame".
"""

import argparse
import pathlib
import sys

import numpy as np

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
THRESH = 0.30


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True)
    ap.add_argument("--scene", required=True)
    ap.add_argument("--dxc", default="dxc")
    ap.add_argument("--shader")
    ap.add_argument("--evals", default="30,40,50,60,66", help="real frame ticks (even) to predict")
    ap.add_argument("--bench", type=int, default=0)
    ap.add_argument("--sizes", default="1280x720,1920x1080", help="sizes timed after the gate (needs --bench)")
    ap.add_argument("--legacy", action="store_true", help="the original passes (mouse-turn flag, tolerance 3, one vector read)")
    ap.add_argument("--variant", default="literal", choices=["literal", "fast", "half"])
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    from chancelm.framegen import flow
    from cf_gpu import Dev
    import improve
    from cf_pipeline import LITERAL, Fast, Literal

    z = np.load(a.scene)
    F = z["frames"].astype(np.float64)
    mx, pitch, focal = z["mx"], z["pitch"], float(z["focal"])
    hor = focal * np.tan(pitch)
    n, h, w, _ = F.shape
    dev = Dev(a.dxc)
    print("GPU:", dev.name, f"{w}x{h}")
    imp = not a.legacy
    pipe = {"literal": lambda: Literal(dev, h, w, focal, shader=a.shader or LITERAL, improved=imp),
            "fast": lambda: Fast(dev, h, w, focal, improved=imp), "half": lambda: Fast(dev, h, w, focal, half=True, improved=imp)}[a.variant]()
    hm = flow.HudMask((h, w)) if a.legacy else improve.HudMask2(flow, (h, w))
    evals = {int(x) for x in a.evals.split(",")}
    rows, ok = [], True
    for i in range(2, max(evals) + 1, 2):
        moved = abs(mx[i - 1] + mx[i]) * focal + abs(hor[i] - hor[i - 2])
        m = hm.update(F[i - 2], F[i], moved) if a.legacy else hm.update(F[i - 2], F[i])
        tp, tn = (mx[i - 1] + mx[i], hor[i] - hor[i - 2]), (mx[i + 1], hor[i + 1] - hor[i])
        pipe.upload(F[i - 2], F[i])
        pipe.set_frame(tp, tn, moved)
        pipe.plan.run()
        if i not in evals:
            continue
        got, gm = pipe.result()
        if a.legacy:
            ref = flow.predict_pixels(F[i - 2], F[i], 0.5, flow.camera(focal, *tp), None, m, turn_next=tn, focal=focal)
        else:
            ref = improve.predict(flow, F[i - 2], F[i], m, tp, tn, focal)
        d = np.abs(got - ref).mean()
        t = F[i + 1]
        rows.append((i, d, (gm != m).sum(), np.abs(got - t).mean(), np.abs(ref - t).mean(), np.abs(F[i] - t).mean()))
        ok &= (d < THRESH if a.variant != "half" else True) and rows[-1][2] <= 0.005 * h * w
        print("tick %d: gpu-numpy %.4f, mask pixels differing %d, error vs truth gpu %.3f numpy %.3f repeat %.3f" % rows[-1])
    r = np.array(rows)
    print(f"mean: gpu-numpy {r[:,1].mean():.4f}; error gpu {r[:,3].mean():.3f}, numpy {r[:,4].mean():.3f}, repeat {r[:,5].mean():.3f}")
    if a.variant == "half":  # analysis at half size is not numpy-exact: gate on the error against the true frame
        ok &= r[:, 3].mean() < r[:, 4].mean() + 0.7 and r[:, 3].mean() < 0.65 * r[:, 5].mean()
        print("half-size analysis gate: error <= numpy + 0.7 and < 0.65 x repeat")
    print("PASS" if ok else "FAIL", f"(threshold {THRESH})")
    if a.bench:
        print(f"wall {pipe.plan.wall(a.bench):.2f} ms/frame")
        t = pipe.plan.timed(10)
        print("GPU ms per pass:", {k: round(v, 3) for k, v in t.items()}, "total", round(sum(t.values()), 3))
    if a.bench:
        for sz in filter(None, a.sizes.split(",")):
            bench_size(dev, a, *map(int, sz.split("x")))
    return 0 if ok else 1


def bench_size(dev, a, W, H):
    """Time at a bigger size on a synthetic pair (a test picture and the same moved by a few pixels): the
    passes do the same work whatever the picture. Pyramid depth grows with the size (levels = 4 + log2(H / 180))."""
    import math

    from cf_pipeline import Fast, Literal

    levels = 4 + round(math.log2(H / 180))
    rng = np.random.default_rng(1)
    base = rng.random((H // 8 + 2, W // 8 + 2, 3)) * 255
    img = np.kron(base, np.ones((8, 8, 1)))[: H + 5, : W + 5]
    prev, cur = img[:H, :W], img[2 : H + 2, 5 : W + 5]
    imp = not a.legacy
    p = {"literal": lambda: Literal(dev, H, W, 0.8 * W, levels=levels, improved=imp),
         "fast": lambda: Fast(dev, H, W, 0.8 * W, levels=levels, improved=imp),
         "half": lambda: Fast(dev, H, W, 0.8 * W, half=True, levels=levels, improved=imp)}[a.variant]()
    p.upload(prev, cur)
    p.set_frame((0.01, 1.0), (0.005, 0.5), 5.0)
    t = p.plan.timed(5)
    print(f"{W}x{H} {a.variant} (levels {levels}): GPU ms by pass", {k: round(v, 2) for k, v in t.items()}, "total", round(sum(t.values()), 2))


if __name__ == "__main__":
    sys.exit(main())
