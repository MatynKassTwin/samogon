"""Numpy reference of the ChanceFrame improvements (the HLSL port in shaders/chanceframe/ follows this file exactly).

hud2   interface mask learnt from the picture itself: the picture counts as "moved" when at least `frac` of the
       (stride-subsampled) pixels changed by `tol` or more. The old rule used the mouse turn only, so it never
       learnt the interface while the player walked or things moved without a mouse turn >= 2 px; and a tolerance of
       3 let flat areas of the world pass as interface. tol 1.5 (was 3).
iter   the per-pixel vector is read where the moving thing will BE: q = t - part * field(q), ITER times (was once,
       at the place the thing WAS). Fixes edges of moving things shifted by half a step of their own motion.
"""

import numpy as np

HUD_TOL, ITERS, STRIDE, FRAC = 1.5, 2, 4, 0.10


class HudMask2:
    def __init__(self, flow, shape, tol=HUD_TOL, need=6, frac=FRAC, stride=STRIDE):
        self.flow, self.tol, self.need, self.frac, self.stride = flow, tol, need, frac, stride
        self.score = np.zeros(shape, dtype=np.int32)

    def update(self, prev, cur):
        fl = self.flow
        d = np.abs(fl.luma(cur) - fl.luma(prev))
        if (d[:: self.stride, :: self.stride] >= self.tol).mean() >= self.frac:
            same = d < self.tol
            self.score = np.maximum(np.where(same, np.minimum(self.score + 1, 3 * self.need), self.score - 2), 0)
        return fl.grow(self.score >= self.need)


def predict(flow, P, C, hud, tp, tn, focal, iters=ITERS, win=5):
    """flow.predict_pixels (turn_next form) with the vector read `iters` times where the thing will be."""
    s = flow._sample
    world, world_prev = flow.without(C, hud), flow.without(P, hud)
    a = flow.camera(focal, *tp)(flow.luma(world_prev))
    b = flow.luma(world)
    field = flow.pixel_field(a, b, flow.motion_pyramid(a, b, block=24), 24, win)
    h, w = b.shape
    ty, tx = flow.turn_coords(h, w, tn[0], tn[1], focal)
    qy, qx = ty, tx
    for _ in range(max(iters, 1)):
        qy, qx = ty - 0.5 * s(field[..., 0], qy, qx), tx - 0.5 * s(field[..., 1], qy, qx)
    return flow._where(hud, C, flow.channels(lambda c: s(c, qy, qx), world))


def make(name, flow, focal):
    """name: '+'-joined parts: hud2, iter (1 read = old), iter2, tol<x>, need<n>, frac<x>."""
    parts = name.split("+")
    st = {}
    kw = {}
    for k in parts:
        for pre, key, cast in (("tol", "tol", float), ("need", "need", int), ("frac", "frac", float)):
            if k.startswith(pre) and k[len(pre):].replace(".", "").isdigit():
                kw[key] = cast(k[len(pre):])
    iters = 2 if "iter2" in parts else 1

    def f(P, C, m, tp, tn):
        if "hud2" in parts:
            st.setdefault("hm", HudMask2(flow, C.shape[:2], **kw))
            m = st["hm"].update(P, C)
        if "iter2" not in parts and "iter" not in parts:
            return flow.predict_pixels(P, C, 0.5, flow.camera(focal, *tp), None, m, turn_next=tn, focal=focal)
        return predict(flow, P, C, m, tp, tn, focal, iters=iters)

    return f
