"""Variants of the fast-ratio numpy pipeline for experiments. variant string: comma list of
clamp<margin> (clamp luma to local min/max of the 3x3 INPUT luma around the nearest input pixel, +/-margin),
gain<g> (out = base + g*(out-base)), lutg<g> (lut multiplied by g), cclamp (chroma), chs<g> (chroma sharpen)."""
import numpy as np
from chancelm.upscale import from_ycc, resize, to_ycc
from csratio import nearest_phase, srgb_dec, srgb_enc
from frmodel import f16

def _nb(lr_y, H, W):
    h, w = lr_y.shape
    p = np.pad(lr_y, 1, mode="edge")
    st = np.stack([p[1 + dy:1 + dy + h, 1 + dx:1 + dx + w] for dy in (-1, 0, 1) for dx in (-1, 0, 1)])
    mn, mx = st.min(0), st.max(0)
    ny, _ = nearest_phase(H, h, 2); nx, _ = nearest_phase(W, w, 2)
    return mn[ny][:, nx], mx[ny][:, nx]

def apply(m, lr, H, W, variant, fp16):
    opts = {}
    for t in variant.split(","):
        for k in ("clamp", "gain", "lutg", "chs", "ca"):
            if t.startswith(k) and t != "base":
                opts[k] = float(t[len(k):] or 0)
    x = lr.astype(np.float64)
    ycc = to_ycc(x)
    y = ycc[..., 0]
    base = resize(y, H, W, "cubic")
    f = f16(m.filters) if fp16 else m.filters
    out = np.einsum("ij,ij->i", m._patches(base), f[m.key_r(y, H, W)]).reshape(H, W)
    lut = m.lut[m.lut_keys_r(y, H, W)] if m.lut is not None else 0
    out = out + lut * opts.get("lutg", 1.0)
    if "gain" in opts:
        out = base + opts["gain"] * (out - base)
    if "clamp" in opts:
        mn, mx = _nb(y, H, W)
        out = np.clip(out, mn - opts["clamp"], mx + opts["clamp"])
    res = resize(ycc, H, W, "cubic")
    if "ca" in opts:
        res[..., 1:] = rs_a(ycc[..., 1:], H, W, -opts["ca"])
    res[..., 0] = out
    if "chs" in opts:
        # chroma detail transfer: add g * (luma detail ratio) -- unsharp on chroma using cubic base
        g = opts["chs"]
        for c in (1, 2):
            ch = res[..., c]
            lo = resize(resize(ycc[..., c], H, W, "cubic"), H, W, "cubic")
            res[..., c] = ch + g * (ch - _blur(ch))
    o = np.clip(from_ycc(res), 0, 255)
    return o

def _blur(a):
    p = np.pad(a, 1, mode="edge")
    return (p[:-2,:-2]+2*p[:-2,1:-1]+p[:-2,2:]+2*p[1:-1,:-2]+4*p[1:-1,1:-1]+2*p[1:-1,2:]+p[2:,:-2]+2*p[2:,1:-1]+p[2:,2:])/16

def _ax(img, n_out, axis, a):
    n_in = img.shape[axis]
    src = (np.arange(n_out) + 0.5) * (n_in / n_out) - 0.5
    base = np.floor(src).astype(int)
    idx = base[:, None] + np.arange(-1, 3)[None, :]
    x = np.abs(src[:, None] - idx)
    wts = np.where(x <= 1, (a + 2) * x**3 - (a + 3) * x**2 + 1, np.where(x < 2, a * x**3 - 5 * a * x**2 + 8 * a * x - 4 * a, 0))
    wts /= wts.sum(1, keepdims=True)
    idx = np.clip(idx, 0, n_in - 1)
    moved = np.moveaxis(img, axis, 0)
    return np.moveaxis(np.einsum("ok,ok...->o...", wts, moved[idx]), 0, axis)

def rs_a(img, H, W, a):
    return _ax(_ax(img, H, 0, a), W, 1, a)
