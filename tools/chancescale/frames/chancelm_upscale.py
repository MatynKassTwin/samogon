"""Copy of ChanceLM src/chancelm/upscale.py (the original is not modified). Only change: calibrate() takes lr_ys
(the real low-res inputs) so that aliased-input training calibrates the buckets on the right base.

ChanceScale: a counted upscaler (no neural nets).

Idea (in the spirit of RAISR, Romano et al. 2016): first upscale with a plain cubic filter, then fix
every output pixel with a small linear filter chosen by a hash of the local picture: gradient angle,
strength, coherence and the pixel's position inside the 2x2 output cell. The filters are learned by
summing (counting) A^T A and A^T b tables per hash bucket over training pictures and solving one
small least-squares system per bucket. Applying it is one table lookup and one dot product per pixel.
"""

from __future__ import annotations

import numpy as np

# ---------------------------------------------------------------- plain resamplers


def _kernel(x: np.ndarray, kind: str) -> np.ndarray:
    x = np.abs(x)
    if kind == "linear":
        return np.maximum(1 - x, 0)
    if kind == "cubic":  # Keys, a = -0.5
        a = -0.5
        return np.where(
            x <= 1,
            (a + 2) * x**3 - (a + 3) * x**2 + 1,
            np.where(x < 2, a * x**3 - 5 * a * x**2 + 8 * a * x - 4 * a, 0),
        )
    if kind == "lanczos":
        return np.where(x < 3, np.sinc(x) * np.sinc(x / 3), 0)
    raise ValueError(kind)


def _resize_axis(img: np.ndarray, n_out: int, axis: int, kind: str) -> np.ndarray:
    n_in = img.shape[axis]
    scale = n_in / n_out
    src = (np.arange(n_out) + 0.5) * scale - 0.5
    rad = {"linear": 1, "cubic": 2, "lanczos": 3}[kind]
    base = np.floor(src).astype(int)
    taps = np.arange(-rad + 1, rad + 1)
    idx = base[:, None] + taps[None, :]
    wts = _kernel(src[:, None] - idx, kind)
    wts /= wts.sum(1, keepdims=True)
    idx = np.clip(idx, 0, n_in - 1)
    moved = np.moveaxis(img, axis, 0)
    out = np.einsum("ok,ok...->o...", wts, moved[idx])
    return np.moveaxis(out, 0, axis)


def resize(img: np.ndarray, h: int, w: int, kind: str = "cubic") -> np.ndarray:
    """Separable resize of an (H, W) or (H, W, C) float picture."""
    return _resize_axis(_resize_axis(img.astype(np.float64), h, 0, kind), w, 1, kind)


def downscale(img: np.ndarray, s: int = 2) -> np.ndarray:
    """Box average by s (how a game renders at lower resolution, roughly)."""
    h, w = img.shape[0] // s * s, img.shape[1] // s * s
    img = img[:h, :w].astype(np.float64)
    return img.reshape(h // s, s, w // s, s, *img.shape[2:]).mean((1, 3))


# ---------------------------------------------------------------- colour helpers


def to_ycc(rgb: np.ndarray) -> np.ndarray:
    m = np.array([[0.299, 0.587, 0.114], [-0.168736, -0.331264, 0.5], [0.5, -0.418688, -0.081312]])
    return rgb @ m.T


def from_ycc(ycc: np.ndarray) -> np.ndarray:
    m = np.array([[1, 0, 1.402], [1, -0.344136, -0.714136], [1, 1.772, 0]])
    return ycc @ m.T


# ---------------------------------------------------------------- the counted filter


class ChanceScale:
    def __init__(
        self, scale: int = 2, patch: int = 7, angles: int = 16, strengths: int = 3, coherences: int = 3
    ):
        self.s, self.p = scale, patch
        self.na, self.ns, self.nc = angles, strengths, coherences
        self.nb = angles * strengths * coherences * scale * scale
        n = patch * patch
        self.ata = np.zeros((self.nb, n, n))
        self.atb = np.zeros((self.nb, n))
        self.count = np.zeros(self.nb, np.int64)
        self.filters: np.ndarray | None = None
        self.base_kind = "cubic"
        self.lut: np.ndarray | None = None
        self.str_edges = np.array([4.0, 16.0])  # set from data in fit()
        self.coh_edges = np.array([0.25, 0.5])

    # -- hashing
    def _hash(self, y: np.ndarray) -> np.ndarray:
        gy, gx = np.gradient(y)
        k = np.array([1, 4, 6, 4, 1], float)
        k /= k.sum()

        def blur(a):
            a = np.apply_along_axis(lambda r: np.convolve(np.pad(r, 2, mode="edge"), k, "valid"), 0, a)
            return np.apply_along_axis(lambda r: np.convolve(np.pad(r, 2, mode="edge"), k, "valid"), 1, a)

        jxx, jyy, jxy = blur(gx * gx), blur(gy * gy), blur(gx * gy)
        tr = jxx + jyy
        dif = np.sqrt((jxx - jyy) ** 2 + 4 * jxy**2)
        l1, l2 = (tr + dif) / 2, (tr - dif) / 2
        ang = 0.5 * np.arctan2(2 * jxy, jxx - jyy)  # -pi/2..pi/2
        a = np.floor((ang + np.pi / 2) / np.pi * self.na).astype(int) % self.na
        st = np.searchsorted(self.str_edges, np.sqrt(np.maximum(l1, 0)))
        sq1, sq2 = np.sqrt(np.maximum(l1, 0)), np.sqrt(np.maximum(l2, 0))
        coh = (sq1 - sq2) / (sq1 + sq2 + 1e-9)
        c = np.searchsorted(self.coh_edges, coh)
        h, w = y.shape
        ph = (np.arange(h)[:, None] % self.s) * self.s + (np.arange(w)[None, :] % self.s)
        return (((a * self.ns + st) * self.nc + c) * self.s * self.s + ph).ravel()

    def _patches(self, y: np.ndarray) -> np.ndarray:
        r = self.p // 2
        pad = np.pad(y, r, mode="edge")
        win = np.lib.stride_tricks.sliding_window_view(pad, (self.p, self.p))
        return win.reshape(-1, self.p * self.p)

    def _base(self, lr_y: np.ndarray, h: int, w: int) -> np.ndarray:
        return resize(lr_y, h, w, self.base_kind)

    def calibrate(self, hr_ys: list[np.ndarray], lr_ys: list[np.ndarray] | None = None) -> None:
        """Pick strength / coherence bucket edges as terciles of the training data."""
        ss, cs = [], []
        step = max(1, len(hr_ys) // 10)
        for j in range(0, len(hr_ys), step):
            hr = hr_ys[j]
            b = self._base(downscale(hr, self.s) if lr_ys is None else lr_ys[j], *hr.shape)
            gy, gx = np.gradient(b)
            g = np.hypot(gx, gy).ravel()
            ss.append(g)
        g = np.concatenate(ss)
        self.str_edges = np.quantile(g, np.arange(1, self.ns) / self.ns)
        del cs

    def add(self, hr_y: np.ndarray, lr_y: np.ndarray | None = None) -> None:
        """lr_y: the low-res input if it is not just the box-downscaled target (e.g. an aliased render)."""
        h, w = hr_y.shape
        base = self._base(downscale(hr_y, self.s) if lr_y is None else lr_y, h, w)
        a = self._patches(base)
        b = hr_y.ravel()
        key = self._hash(base)
        order = np.argsort(key, kind="stable")
        ks, starts = np.unique(key[order], return_index=True)
        ends = np.append(starts[1:], len(order))
        for k, s0, s1 in zip(ks, starts, ends, strict=False):
            idx = order[s0:s1]
            ak = a[idx]
            self.ata[k] += ak.T @ ak
            self.atb[k] += ak.T @ b[idx]
            self.count[k] += len(idx)

    def solve(self, ridge: float = 1.0) -> None:
        n = self.p * self.p
        ident = np.zeros(n)
        ident[n // 2] = 1.0  # fallback: keep the cubic pixel
        f = np.tile(ident, (self.nb, 1))
        for k in np.nonzero(self.count > 2 * n)[0]:
            m = self.ata[k] + ridge * np.eye(n)
            v = self.atb[k] + ridge * ident
            f[k] = np.linalg.solve(m, v)
        self.filters = f

    def upscale_y(self, lr_y: np.ndarray, lut: bool = True) -> np.ndarray:
        h, w = lr_y.shape[0] * self.s, lr_y.shape[1] * self.s
        base = self._base(lr_y, h, w)
        out = np.einsum("ij,ij->i", self._patches(base), self.filters[self._hash(base)]).reshape(h, w)
        if lut and self.lut is not None:
            out = out + self.lut[self._lut_keys(lr_y)]
        return out

    # -- second stage: a counted table of corrections keyed by the low-res 3x3 pattern
    LUT_OFF = ((-1, 0), (0, -1), (0, 1), (1, 0), (-1, -1), (-1, 1), (1, -1), (1, 1))
    LUT_Q = (-16.0, -4.0, 4.0, 16.0)

    def _lut_keys(self, lr: np.ndarray) -> np.ndarray:
        h, w = lr.shape
        p = np.pad(lr, 1, mode="edge")
        k = np.zeros((h, w), np.int64)
        nq = len(self.LUT_Q) + 1
        for dy, dx in self.LUT_OFF:
            k = k * nq + np.digitize(p[1 + dy : 1 + dy + h, 1 + dx : 1 + dx + w] - lr, self.LUT_Q)
        s = self.s
        big = np.repeat(np.repeat(k, s, 0), s, 1)
        ph = (np.arange(s * h)[:, None] % s) * s + (np.arange(s * w)[None, :] % s)
        return big * s * s + ph

    def fit_lut(self, hr_ys: list[np.ndarray], flips: bool = True, shrink: float = 60.0, lr_ys=None) -> None:
        """Average residual (true - filtered) per key; rare keys pulled to 0 by `shrink` pseudo-counts."""
        nk = (len(self.LUT_Q) + 1) ** len(self.LUT_OFF) * self.s * self.s
        tot, cnt = np.zeros(nk), np.zeros(nk)
        for j, y in enumerate(hr_ys):
            lo = downscale(y, self.s) if lr_ys is None else lr_ys[j]
            pairs = ((y, lo), (y[:, ::-1], lo[:, ::-1]), (y[::-1], lo[::-1]), (y[::-1, ::-1], lo[::-1, ::-1]))
            for v, lr in pairs if flips else pairs[:1]:
                v, lr = np.ascontiguousarray(v), np.ascontiguousarray(lr)
                k = self._lut_keys(lr).ravel()
                np.add.at(tot, k, (v - self.upscale_y(lr, lut=False)).ravel())
                np.add.at(cnt, k, 1)
        self.lut = (tot / (cnt + shrink)).astype(np.float32)

    def upscale(self, lr_rgb: np.ndarray) -> np.ndarray:
        ycc = to_ycc(lr_rgb.astype(np.float64))
        h, w = lr_rgb.shape[0] * self.s, lr_rgb.shape[1] * self.s
        out = resize(ycc, h, w, "cubic")
        out[..., 0] = self.upscale_y(ycc[..., 0])
        return np.clip(from_ycc(out), 0, 255)

    def save(self, path: str) -> None:
        np.savez_compressed(
            path,
            filters=self.filters,
            str_edges=self.str_edges,
            coh_edges=self.coh_edges,
            cfg=np.array([self.s, self.p, self.na, self.ns, self.nc]),
            lut=self.lut if self.lut is not None else np.zeros(0, np.float32),
        )

    @classmethod
    def load(cls, path: str) -> ChanceScale:
        d = np.load(path)
        s, p, na, ns, nc = (int(v) for v in d["cfg"])
        m = cls(s, p, na, ns, nc)
        m.filters, m.str_edges, m.coh_edges = d["filters"], d["str_edges"], d["coh_edges"]
        if "lut" in d.files and d["lut"].size:
            m.lut = d["lut"]
        return m
