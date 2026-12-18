"""ChanceFrame pipelines built from the HLSL passes: `literal` (pass for pass the numpy reference)."""

import numpy as np

from cf_gpu import SHADER_DIR, Dev, Plan

LITERAL = SHADER_DIR / "chanceframe.hlsl"


HUD_TOL, ITERS, MOVED_STRIDE, MOVED_FRAC = 1.5, 2, 4, 0.10  # improved settings (see improve.py, docs/opt/framegen.md)


def add_hud(P, sh, b, h, w, improved):
    assert MOVED_STRIDE >= 1  # CSMoved divides by STRIDE
    """Interface mask pass. improved: the picture itself says whether it moved (CSMoved) and the tolerance is tighter;
    legacy: the caller's mouse-turn flag (cb MOVED) and tolerance 3."""
    if improved:
        P.add(sh, "CSMoved", [b["prev"], b["cur"], b["moved"]], (1, 1, 1), H=h, W=w, TOL=HUD_TOL, STRIDE=MOVED_STRIDE, FRAC=MOVED_FRAC)
        P.add(sh, "CSHud2", [b["prev"], b["cur"], b["score"], b["mask0"], b["moved"]], g2(h, w), H=h, W=w, TOL=HUD_TOL, NEED=6)
    else:
        P.add(sh, "CSHud", [b["prev"], b["cur"], b["score"], b["mask0"]], g2(h, w), H=h, W=w, TOL=3.0, NEED=6, MOVED=1)


def g2(h, w, t=16):
    return ((w + t - 1) // t, (h + t - 1) // t, 1)


class Literal:
    """flow.predict_pixels (block 24, 4 levels, window 5) plus flow.HudMask, on the card."""

    def __init__(self, dev: Dev, h, w, focal, block=24, levels=4, cs=3, refine=1, lam=0.5, win=5, shader=LITERAL, improved=True):
        self.dev, self.h, self.w, self.focal, self.improved = dev, h, w, focal, improved
        n = h * w
        B = dev.buffer
        self.b = {k: B(s) for k, s in dict(prev=n*3, cur=n*3, wprev=n*3, wcur=n*3, out=n*3, mask0=n, mask=n, score=n,
                  l0=n, t1=n, t2=n, err=n*10, field=n*2, zero=2, moved=2).items()}  # fmt: skip
        b = self.b
        dev.write(b["score"], np.zeros(n)); dev.write(b["zero"], np.zeros(2))  # noqa: E702
        self.sizes = [(h >> l, w >> l) for l in range(levels)]
        self.lp = [B(a * c) for a, c in self.sizes]
        self.lc = [B(a * c) for a, c in self.sizes]
        bs = [max(block >> l, 2) if l else block for l in range(levels)]
        self.mv = [B((a // bb) * (c // bb) * 2) for (a, c), bb in zip(self.sizes, bs)]
        P = Plan(dev)
        self.plan = P
        sh = shader
        add_hud(P, sh, b, h, w, improved)
        self.hud = P.passes[-1]
        P.add(sh, "CSGrow", [b["mask0"], b["mask"]], g2(h, w), H=h, W=w, RAD=2)
        for s, d in (("prev", "wprev"), ("cur", "wcur")):
            P.add(sh, "CSWithout", [b[s], b["mask"], b[d]], ((h + 63) // 64, 1, 1), H=h, W=w)
        P.add(sh, "CSLuma", [b["wprev"], b["l0"]], g2(h, w), H=h, W=w)
        self.turn = P.add(sh, "CSTurn", [b["l0"], b["t1"]], g2(h, w), H=h, W=w, F=focal)
        self.shy = P.add(sh, "CSShiftY", [b["t1"], self.lp[0]], g2(h, w), H=h, W=w)
        P.add(sh, "CSLuma", [b["wcur"], self.lc[0]], g2(h, w), H=h, W=w)
        for l in range(1, levels):
            a, c = self.sizes[l - 1]
            for pyr in (self.lp, self.lc):
                P.add(sh, "CSHalf", [pyr[l - 1], pyr[l]], g2(a // 2, c // 2), H=a, W=c)
        for l in range(levels - 1, -1, -1):
            a, c = self.sizes[l]
            first = l == levels - 1
            ph, pw = (1, 1) if first else (self.sizes[l + 1][0] // bs[l + 1], self.sizes[l + 1][1] // bs[l + 1])
            par = b["zero"] if first else self.mv[l + 1]
            P.add(sh, "CSSearch", [self.lp[l], self.lc[l], par, self.mv[l]], g2(a // bs[l], c // bs[l], 8), H=a, W=c,
                  BS=bs[l], R=cs if first else refine, LAM=lam, FIRST=int(first), PH=ph, PW=pw, SUB=int(l == 0))  # fmt: skip
        P.add(sh, "CSCandErr", [self.lp[0], self.lc[0], self.mv[0], b["err"]], g2(h, w), H=h, W=w, BS=block)
        P.add(sh, "CSPick", [b["err"], None, self.mv[0], b["field"]], g2(h, w), H=h, W=w, BS=block, WIN=win)
        self.final = P.add(sh, "CSFinal", [b["wcur"], b["mask"], b["cur"], b["field"], b["out"]], g2(h, w), H=h, W=w, F=focal, PART=0.5, ITER=ITERS if improved else 1)

    def set_frame(self, turn_prev, turn_next, moved, part=0.5):
        if not self.improved:  # CSMoved decides from the picture; only legacy CSHud reads this flag
            self.hud.cb["MOVED"] = int(moved >= 2.0)
        self.turn.cb.update(ANG=turn_prev[0], DY=turn_prev[1]); self.shy.cb.update(DY=turn_prev[1])  # noqa: E702
        self.final.cb.update(TURN=1, ANG=turn_next[0], DY=turn_next[1], PART=part)
        for p in self.plan.passes:
            p.push()

    def upload(self, prev, cur):
        self.dev.write(self.b["prev"], prev); self.dev.write(self.b["cur"], cur)  # noqa: E702

    def result(self):
        n = self.h * self.w
        return self.dev.read(self.b["out"], n * 3).reshape(self.h, self.w, 3), self.dev.read(self.b["mask"], n).reshape(self.h, self.w) > 0.5


FAST = SHADER_DIR / "chanceframe_fast.hlsl"
LIT = LITERAL


class Fast:
    """The fast passes. half=False: analysis at full size (must still match numpy); half=True: brightness,
    pyramid, block search and per-pixel choice at half size, the picture sampled at full size (quality gate)."""

    def __init__(self, dev: Dev, h, w, focal, half=False, block=24, levels=4, cs=3, refine=1, lam=0.5, winc=None, improved=True):
        self.dev, self.h, self.w, self.half, self.improved = dev, h, w, half, improved
        winc = winc or (2 if half else 5)
        s = 2 if half else 1
        ha, wa = h // s, w // s
        fa = focal / s
        n, na = h * w, ha * wa
        B = dev.buffer
        self.b = b = {k: B(v) for k, v in dict(prev=n*3, cur=n*3, wprev=n*3, wcur=n*3, out=n*3, mask0=n, mask=n, score=n,
                      l0=na, t1=na, field=na * 2, zero=2, moved=2).items()}  # fmt: skip
        dev.write(b["score"], np.zeros(n)); dev.write(b["zero"], np.zeros(2))  # noqa: E702
        lv = levels - (1 if half else 0)
        b0 = block // s
        self.sizes = [(ha >> l, wa >> l) for l in range(lv)]
        bs = [max(b0 >> l, 2) if l else b0 for l in range(lv)]
        self.lp = [B(a * c) for a, c in self.sizes]
        self.lc = [B(a * c) for a, c in self.sizes]
        self.mv = [B((a // q) * (c // q) * 2) for (a, c), q in zip(self.sizes, bs)]
        P = self.plan = Plan(dev)
        add_hud(P, LIT, b, h, w, improved)
        self.hud = P.passes[-1]
        P.add(LIT, "CSGrow", [b["mask0"], b["mask"]], g2(h, w), H=h, W=w, RAD=2)
        P.add(FAST, "CSWithoutPix", [b["cur"], b["mask"], b["wcur"]], g2(h, w), H=h, W=w)
        if half:
            P.add(FAST, "CSLumaHalf", [b["prev"], b["mask"], b["l0"]], g2(ha, wa), H=h, W=w)
            P.add(FAST, "CSLumaHalf", [b["cur"], b["mask"], self.lc[0]], g2(ha, wa), H=h, W=w)
        else:
            P.add(FAST, "CSWithoutPix", [b["prev"], b["mask"], b["wprev"]], g2(h, w), H=h, W=w)
            P.add(LIT, "CSLuma", [b["wprev"], b["l0"]], g2(h, w), H=h, W=w)
            P.add(LIT, "CSLuma", [b["wcur"], self.lc[0]], g2(h, w), H=h, W=w)
        self.turn = P.add(LIT, "CSTurn", [b["l0"], b["t1"]], g2(ha, wa), H=ha, W=wa, F=fa)
        self.shy = P.add(LIT, "CSShiftY", [b["t1"], self.lp[0]], g2(ha, wa), H=ha, W=wa)
        for l in range(1, lv):
            a, c = self.sizes[l - 1]
            for pyr in (self.lp, self.lc):
                P.add(LIT, "CSHalf", [pyr[l - 1], pyr[l]], g2(a // 2, c // 2), H=a, W=c)
        for l in range(lv - 1, -1, -1):
            a, c = self.sizes[l]
            first = l == lv - 1
            ph, pw = (1, 1) if first else (self.sizes[l + 1][0] // bs[l + 1], self.sizes[l + 1][1] // bs[l + 1])
            par = b["zero"] if first else self.mv[l + 1]
            P.add(FAST, "CSSearchWG", [self.lp[l], self.lc[l], par, self.mv[l]], (c // bs[l], a // bs[l], 1), H=a, W=c,
                  BS=bs[l], R=cs if first else refine, LAM=lam, FIRST=int(first), PH=ph, PW=pw, SUB=int(l == 0))  # fmt: skip
        P.add(FAST, "CSPickFused", [self.lp[0], self.lc[0], self.mv[0], b["field"]], g2(ha, wa), defines=(f"WINC={winc}",), H=ha, W=wa, BS=b0)
        self.final = P.add(FAST, "CSFinalH", [b["wcur"], b["mask"], b["cur"], b["field"], b["out"]], g2(h, w), H=h, W=w,
                           PH=ha, PW=wa, FS=float(s), F=focal, PART=0.5, ITER=ITERS if improved else 1)  # fmt: skip
        self.s = s

    def set_frame(self, turn_prev, turn_next, moved, part=0.5):
        s = self.s
        if not self.improved:  # CSMoved decides from the picture; only legacy CSHud reads this flag
            self.hud.cb["MOVED"] = int(moved >= 2.0)
        self.turn.cb.update(ANG=turn_prev[0], DY=turn_prev[1] / s)
        self.shy.cb.update(DY=turn_prev[1] / s)
        self.final.cb.update(TURN=1, ANG=turn_next[0], DY=turn_next[1], PART=part)
        for p in self.plan.passes:
            p.push()

    upload = Literal.upload
    result = Literal.result
