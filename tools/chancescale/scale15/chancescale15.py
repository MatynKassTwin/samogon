"""ChanceScale for the scale 3/2 (720p -> 1080p in one step). numpy reference and trainer.

Same idea as ChanceLM chancelm/upscale.py (cubic base, one learned 7x7 filter per pixel picked by a hash of
the structure tensor, plus a counted pattern table), changed for a non-integer ratio:

* output pixel o takes its source position (o + 0.5) / 1.5 - 0.5; the base is the Keys cubic resize to the
  output size (ChanceLM's resize() already does exactly this for any ratio);
* the sub-pixel phase repeats every 3 output pixels (= 2 input pixels) per axis: ph = (y % 3) * 3 + x % 3,
  so 9 phases instead of 4;
* the hash (16 angles x NS strengths x NC coherences) is computed on the base at output size, as before;
* pattern table key: the 3x3 neighbourhood (8 quantised differences, as before) around the NEAREST input
  pixel of the output pixel. Nearest = round(src) = floor((o + 0.5) / 1.5) = (2 * o + 1) // 3. The table is
  indexed by key * 9 + ph, and ph tells where the output pixel sits relative to that input pixel.

Requires the input to have an even height and width (so that 1.5x is an integer). Needs the ChanceLM
sources on the path (only for the plain resamplers).
"""

from __future__ import annotations

import numpy as np
from chancelm.upscale import from_ycc, resize, to_ycc

P = 3  # period of the phase pattern in output pixels
NPH = P * P
LUT_OFF = ((-1, 0), (0, -1), (0, 1), (1, 0), (-1, -1), (-1, 1), (1, -1), (1, 1))
LUT_Q = (-16.0, -4.0, 4.0, 16.0)


def out_size(h: int, w: int) -> tuple[int, int]:
    assert h % 2 == 0 and w % 2 == 0, "input size must be even"
    return h * 3 // 2, w * 3 // 2


def _blur5(a: np.ndarray) -> np.ndarray:
    """5-tap binomial blur along both axes, edge pixels repeat (same as ChanceLM and the shader)."""
    k = (1 / 16, 4 / 16, 6 / 16, 4 / 16, 1 / 16)
    for ax in (0, 1):
        n = a.shape[ax]
        pad = [(0, 0), (0, 0)]
        pad[ax] = (2, 2)
        p = np.pad(a, pad, mode="edge")
        sl = lambda i: p[i : i + n] if ax == 0 else p[:, i : i + n]  # noqa: E731
        a = sum(kk * sl(i) for i, kk in enumerate(k))
    return a


class ChanceScale15:
    def __init__(self, patch: int = 7, angles: int = 16, strengths: int = 5, coherences: int = 3):
        self.s = P  # stored in the file as "s"; the real ratio is 3/2
        self.p = patch
        self.na, self.ns, self.nc = angles, strengths, coherences
        self.nb = angles * strengths * coherences * NPH
        n = patch * patch
        self.ata = np.zeros((self.nb, n, n))
        self.atb = np.zeros((self.nb, n))
        self.count = np.zeros(self.nb, np.int64)
        self.filters: np.ndarray | None = None
        self.lut: np.ndarray | None = None
        self.str_edges = np.array([4.0, 16.0])
        self.coh_edges = np.array([0.25, 0.5])

    # ---- hash ----
    def _tensor(self, y: np.ndarray):
        gy, gx = np.gradient(y)
        jxx, jyy, jxy = _blur5(gx * gx), _blur5(gy * gy), _blur5(gx * gy)
        tr = jxx + jyy
        dif = np.sqrt((jxx - jyy) ** 2 + 4 * jxy**2)
        return (tr + dif) / 2, (tr - dif) / 2, jxx, jyy, jxy

    def _hash(self, y: np.ndarray) -> np.ndarray:
        l1, l2, jxx, jyy, jxy = self._tensor(y)
        ang = 0.5 * np.arctan2(2 * jxy, jxx - jyy)
        a = np.floor((ang + np.pi / 2) / np.pi * self.na).astype(int) % self.na
        sq1, sq2 = np.sqrt(np.maximum(l1, 0)), np.sqrt(np.maximum(l2, 0))
        st = np.searchsorted(self.str_edges, sq1)
        c = np.searchsorted(self.coh_edges, (sq1 - sq2) / (sq1 + sq2 + 1e-9))
        h, w = y.shape
        ph = (np.arange(h)[:, None] % P) * P + (np.arange(w)[None, :] % P)
        return (((a * self.ns + st) * self.nc + c) * NPH + ph).ravel()

    def calibrate(self, lr_ys: list[np.ndarray]) -> None:
        """Strength bucket edges = quantiles of sqrt(l1) of the structure tensor of the base (equal-mass buckets)."""
        s = []
        for lr in lr_ys:
            b = resize(lr, *out_size(*lr.shape), "cubic")[::2, ::2]
            s.append(np.sqrt(np.maximum(self._tensor(b)[0], 0)).ravel())
        self.str_edges = np.quantile(np.concatenate(s), np.arange(1, self.ns) / self.ns)

    # ---- training / apply ----
    def _patch_strip(self, pad: np.ndarray, r0: int, r1: int, w: int) -> np.ndarray:
        win = np.lib.stride_tricks.sliding_window_view(pad[r0 : r1 + self.p - 1], (self.p, self.p))
        return win.reshape(-1, self.p * self.p)

    def _padded_base(self, lr_y: np.ndarray):
        h, w = out_size(*lr_y.shape)
        base = resize(lr_y, h, w, "cubic")
        r = self.p // 2
        return base, np.pad(base, r, mode="edge")

    def add(self, hr_y: np.ndarray, lr_y: np.ndarray, strip: int = 90) -> None:
        base, pad = self._padded_base(lr_y)
        h, w = base.shape
        key_all = self._hash(base).reshape(h, w)
        for r0 in range(0, h, strip):
            r1 = min(h, r0 + strip)
            a = self._patch_strip(pad, r0, r1, w)
            b = hr_y[r0:r1].ravel()
            key = key_all[r0:r1].ravel()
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
        ident[n // 2] = 1.0
        f = np.tile(ident, (self.nb, 1))
        for k in np.nonzero(self.count > 2 * n)[0]:
            f[k] = np.linalg.solve(self.ata[k] + ridge * np.eye(n), self.atb[k] + ridge * ident)
        self.filters = f

    def upscale_y(self, lr_y: np.ndarray, lut: bool = True, strip: int = 90) -> np.ndarray:
        base, pad = self._padded_base(lr_y)
        h, w = base.shape
        key = self._hash(base).reshape(h, w)
        out = np.empty((h, w))
        for r0 in range(0, h, strip):
            r1 = min(h, r0 + strip)
            a = self._patch_strip(pad, r0, r1, w)
            out[r0:r1] = np.einsum("ij,ij->i", a, self.filters[key[r0:r1].ravel()]).reshape(r1 - r0, w)
        if lut and self.lut is not None:
            out = out + self.lut[self._lut_keys(lr_y)]
        return out

    # ---- pattern table ----
    def _lut_keys(self, lr: np.ndarray) -> np.ndarray:
        h, w = lr.shape
        p = np.pad(lr, 1, mode="edge")
        k = np.zeros((h, w), np.int64)
        for dy, dx in LUT_OFF:
            k = k * (len(LUT_Q) + 1) + np.digitize(p[1 + dy : 1 + dy + h, 1 + dx : 1 + dx + w] - lr, LUT_Q)
        H, W = out_size(h, w)
        ly = (2 * np.arange(H) + 1) // 3  # nearest input pixel
        lx = (2 * np.arange(W) + 1) // 3
        big = k[ly][:, lx]
        ph = (np.arange(H)[:, None] % P) * P + (np.arange(W)[None, :] % P)
        return big * NPH + ph

    def fit_lut(self, hr_ys: list[np.ndarray], lr_ys: list[np.ndarray], flips: bool = True, shrink: float = 60.0) -> None:
        nk = (len(LUT_Q) + 1) ** len(LUT_OFF) * NPH
        tot, cnt = np.zeros(nk), np.zeros(nk)
        for y, lo in zip(hr_ys, lr_ys, strict=True):
            pairs = [(y, lo)] + ([(y[:, ::-1], lo[:, ::-1])] if flips else [])  # mirror keeps the 1.5x phase geometry
            for v, lr in pairs:
                v, lr = np.ascontiguousarray(v), np.ascontiguousarray(lr)
                k = self._lut_keys(lr).ravel()
                np.add.at(tot, k, (v - self.upscale_y(lr, lut=False)).ravel())
                np.add.at(cnt, k, 1)
        self.lut = (tot / (cnt + shrink)).astype(np.float32)

    def upscale(self, lr_rgb: np.ndarray, lut: bool = True) -> np.ndarray:
        ycc = to_ycc(lr_rgb.astype(np.float64))
        out = resize(ycc, *out_size(*lr_rgb.shape[:2]), "cubic")
        out[..., 0] = self.upscale_y(ycc[..., 0], lut=lut)
        return np.clip(from_ycc(out), 0, 255)

    # ---- files ----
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
    def load(cls, path: str) -> ChanceScale15:
        d = np.load(path)
        s, p, na, ns, nc = (int(v) for v in d["cfg"])
        assert s == P
        m = cls(p, na, ns, nc)
        m.filters, m.str_edges, m.coh_edges = d["filters"], d["str_edges"], d["coh_edges"]
        if "lut" in d.files and d["lut"].size:
            m.lut = d["lut"]
        return m
