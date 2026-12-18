"""ChanceScale variants: patch size, angle buckets, hash at output or LOW resolution. Numpy reference."""
import numpy as np
from chancelm.upscale import ChanceScale, downscale, resize, to_ycc, from_ycc

KB = {5: np.array([1, 4, 6, 4, 1], float) / 16, 3: np.array([1, 2, 1], float) / 4}


def blur(a, k):
    r = len(k) // 2
    p = np.pad(a, r, mode="edge")
    h, w = a.shape
    out = sum(k[i] * p[i:i + h, r:r + w] for i in range(len(k)))
    p = np.pad(out, r, mode="edge")
    return sum(k[i] * p[r:r + h, i:i + w] for i in range(len(k)))


class CS(ChanceScale):
    def __init__(self, patch=7, angles=16, strengths=3, coherences=3, hash_mode="out", blur_n=5):
        super().__init__(2, patch, angles, strengths, coherences)
        self.hash_mode, self.blur_n = hash_mode, blur_n

    def _tensor_bucket(self, y):
        """bucket (a, st, c) combined index of the structure tensor of y (any resolution)"""
        gy, gx = np.gradient(y)
        k = KB[self.blur_n]
        jxx, jyy, jxy = blur(gx * gx, k), blur(gy * gy, k), blur(gx * gy, k)
        tr = jxx + jyy
        dif = np.sqrt((jxx - jyy) ** 2 + 4 * jxy ** 2)
        l1, l2 = (tr + dif) / 2, (tr - dif) / 2
        ang = 0.5 * np.arctan2(2 * jxy, jxx - jyy)
        a = np.floor((ang + np.pi / 2) / np.pi * self.na).astype(int) % self.na
        sq1, sq2 = np.sqrt(np.maximum(l1, 0)), np.sqrt(np.maximum(l2, 0))
        st = np.searchsorted(self.str_edges, sq1)
        c = np.searchsorted(self.coh_edges, (sq1 - sq2) / (sq1 + sq2 + 1e-9))
        return (a * self.ns + st) * self.nc + c

    def _key(self, lr_y, base):
        if self.hash_mode == "out":
            tb = self._tensor_bucket(base)
        else:
            tb = np.repeat(np.repeat(self._tensor_bucket(lr_y), 2, 0), 2, 1)
        h, w = tb.shape
        ph = (np.arange(h)[:, None] % 2) * 2 + (np.arange(w)[None, :] % 2)
        return (tb * 4 + ph).ravel()

    def calibrate(self, hr_ys):
        g = []
        for hr in hr_ys[:: max(1, len(hr_ys) // 10)]:
            lr = downscale(hr, 2)
            y = self._base(lr, *hr.shape) if self.hash_mode == "out" else lr
            gy, gx = np.gradient(y)
            g.append(np.hypot(gx, gy).ravel())
        self.str_edges = np.quantile(np.concatenate(g), np.arange(1, self.ns) / self.ns)

    def add(self, hr_y, lr_y=None):
        h, w = hr_y.shape
        lr = downscale(hr_y, 2) if lr_y is None else lr_y
        base = self._base(lr, h, w)
        a = self._patches(base)
        b = hr_y.ravel()
        key = self._key(lr, base)
        order = np.argsort(key, kind="stable")
        ks, starts = np.unique(key[order], return_index=True)
        ends = np.append(starts[1:], len(order))
        for k, s0, s1 in zip(ks, starts, ends):
            ak = a[order[s0:s1]]
            self.ata[k] += ak.T @ ak
            self.atb[k] += ak.T @ b[order[s0:s1]]
            self.count[k] += len(ak)

    def upscale_y(self, lr_y, lut=True):
        h, w = lr_y.shape[0] * 2, lr_y.shape[1] * 2
        base = self._base(lr_y, h, w)
        out = np.einsum("ij,ij->i", self._patches(base), self.filters[self._key(lr_y, base)]).reshape(h, w)
        if lut and self.lut is not None:
            out = out + self.lut[self._lut_keys(lr_y)]
        return out

    def upscale(self, lr_rgb, lut=True):
        ycc = to_ycc(lr_rgb.astype(np.float64))
        h, w = lr_rgb.shape[0] * 2, lr_rgb.shape[1] * 2
        out = resize(ycc, h, w, "cubic")
        out[..., 0] = self.upscale_y(ycc[..., 0], lut)
        return np.clip(from_ycc(out), 0, 255)

    @classmethod
    def load(cls, path):
        d = np.load(path)
        s, p, na, ns, nc = (int(v) for v in d["cfg"])
        m = cls(p, na, ns, nc)
        m.filters, m.str_edges, m.coh_edges = d["filters"], d["str_edges"], d["coh_edges"]
        if "lut" in d.files and d["lut"].size:
            m.lut = d["lut"]
        return m
