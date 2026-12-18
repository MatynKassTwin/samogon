"""Small ChanceScale model (3x3 patch, 8 angles, 3x3 buckets, tensor hash at INPUT resolution with a 3-tap blur,
pattern table, 2x2 phase classes) for ARBITRARY ratios: numpy reference of shaders/chancescale/chancescale_fast_ratio.hlsl.

    s = (O + 0.5) / R - 0.5, n = floor(s + 0.5) (clamped), phase bit = (s - n >= 0), ph = 2 * bitY + bitX
    base  = cubic (Keys a = -0.5) resample of the input luma to the output grid
    bucket = structure-tensor bucket of the input pixel n (np.gradient, 3x3 binomial blur, edge padded)
    out   = sum(filter[bucket * 4 + ph] * 3x3 patch of base (edge padded)) + lut[key(3x3 input pattern at n) * 4 + ph]
At R = 2 exactly this is small/variants.CS(patch 3, hash "low", blur 3).
Needs ChanceLM (src) and tools/chancescale/{small,ratio} on sys.path (done by the callers).
"""
import pathlib
import sys

import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "small"))
sys.path.insert(0, str(HERE.parent / "ratio"))
from csratio import nearest_phase, srgb_dec, srgb_enc  # noqa: E402
from variants import CS  # noqa: E402
from chancelm.upscale import from_ycc, resize, to_ycc  # noqa: E402


def f16(a):
    return np.asarray(a, np.float32).astype(np.float16).astype(np.float64)


class FR(CS):
    def __init__(self, angles=8, strengths=3, coherences=3):
        super().__init__(3, angles, strengths, coherences, "low", 3)
        self.r_lo, self.r_hi = 1.3, 2.7

    # ---- keys
    def key_r(self, lr_y, H, W):
        h, w = lr_y.shape
        tb = self._tensor_bucket(lr_y)
        ny, py = nearest_phase(H, h, 2)
        nx, px = nearest_phase(W, w, 2)
        return (tb[ny][:, nx] * 4 + py[:, None] * 2 + px[None, :]).ravel()

    def lut_keys_r(self, lr, H, W):
        h, w = lr.shape
        p = np.pad(lr, 1, mode="edge")
        kk = np.zeros((h, w), np.int64)
        nq = len(self.LUT_Q) + 1
        for dy, dx in self.LUT_OFF:
            kk = kk * nq + np.digitize(p[1 + dy : 1 + dy + h, 1 + dx : 1 + dx + w] - lr, self.LUT_Q)
        ny, py = nearest_phase(H, h, 2)
        nx, px = nearest_phase(W, w, 2)
        return kk[ny][:, nx] * 4 + (py[:, None] * 2 + px[None, :])

    # ---- training
    def add_r(self, hr_y, lr_y):
        H, W = hr_y.shape
        base = resize(lr_y, H, W, "cubic")
        a = self._patches(base)
        b = hr_y.ravel()
        key = self.key_r(lr_y, H, W)
        order = np.argsort(key, kind="stable")
        ks, st = np.unique(key[order], return_index=True)
        en = np.append(st[1:], len(order))
        for k, s0, s1 in zip(ks, st, en):
            ak = a[order[s0:s1]]
            self.ata[k] += ak.T @ ak
            self.atb[k] += ak.T @ b[order[s0:s1]]
            self.count[k] += len(ak)

    def fit_lut_r(self, pairs, shrink=60.0):
        nk = 5**8 * 4
        tot, cnt = np.zeros(nk), np.zeros(nk)
        for y, lr in pairs:
            for fy, fx in ((1, 1), (1, -1), (-1, 1), (-1, -1)):
                v = np.ascontiguousarray(y[::fy, ::fx])
                l = np.ascontiguousarray(lr[::fy, ::fx])
                k = self.lut_keys_r(l, *v.shape).ravel()
                np.add.at(tot, k, (v - self.upscale_y_r(l, *v.shape, lut=False)).ravel())
                np.add.at(cnt, k, 1)
        self.lut = (tot / (cnt + shrink)).astype(np.float32)

    # ---- inference (float64; fp16 = round the filters to half like the GPU table)
    def nb_clamp_r(self, lr_y, out):
        """Ringing guard (shader CS_NBCLAMP): luma limited to min..max of the 3x3 input neighbourhood of the nearest input pixel."""
        H, W = out.shape
        h, w = lr_y.shape
        p = np.pad(lr_y, 1, mode="edge")
        st = np.stack([p[1 + dy : 1 + dy + h, 1 + dx : 1 + dx + w] for dy in (-1, 0, 1) for dx in (-1, 0, 1)])
        ny, _ = nearest_phase(H, h, 2)
        nx, _ = nearest_phase(W, w, 2)
        return np.clip(out, st.min(0)[ny][:, nx], st.max(0)[ny][:, nx])

    def upscale_y_r(self, lr_y, H, W, lut=True, fp16=False, nbclamp=False):
        base = resize(lr_y, H, W, "cubic")
        f = f16(self.filters) if fp16 else self.filters
        out = np.einsum("ij,ij->i", self._patches(base), f[self.key_r(lr_y, H, W)]).reshape(H, W)
        if lut and self.lut is not None:
            out = out + self.lut[self.lut_keys_r(lr_y, H, W)]
        if nbclamp:
            out = self.nb_clamp_r(lr_y, out)
        return out

    def upscale_r(self, lr_rgb, H, W, in_mode=0, lut=True, fp16=False, nbclamp=False):
        x = lr_rgb.astype(np.float64)
        if in_mode == 1:
            x = srgb_enc(x / 255.0) * 255.0
        ycc = to_ycc(x)
        out = resize(ycc, H, W, "cubic")
        out[..., 0] = self.upscale_y_r(ycc[..., 0], H, W, lut, fp16, nbclamp)
        out = np.clip(from_ycc(out), 0, 255)
        if in_mode == 1:
            out = srgb_dec(out / 255.0) * 255.0
        return out

    def save(self, path):
        super().save(path)
        d = dict(np.load(path))
        d["ratio_range"] = np.array([self.r_lo, self.r_hi])
        np.savez_compressed(path, **d)

    @classmethod
    def load(cls, path):
        d = np.load(path)
        s, p, na, ns, nc = (int(v) for v in d["cfg"])
        assert p == 3
        m = cls(na, ns, nc)
        m.filters, m.str_edges, m.coh_edges = d["filters"], d["str_edges"], d["coh_edges"]
        if "lut" in d.files and d["lut"].size:
            m.lut = d["lut"]
        if "ratio_range" in d.files:
            m.r_lo, m.r_hi = (float(v) for v in d["ratio_range"])
        return m
