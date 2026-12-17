"""ChanceScale for arbitrary (non-integer) ratios: numpy reference.

    source position   s = (O + 0.5) / R - 0.5            (R = out / in per axis)
    nearest input px  n = floor(s + 0.5)                  (clamped to the picture)
    offset            d = s - n in [-0.5, 0.5)
    phase bit         p = 1 if d >= 0 else 0              (input pixel is to the left / right of the output pixel)
    phase             ph = 2 * py + px

At R = 2 this gives px = O % 2, n = O // 2: identical to the old hard-coded x2 code.
The base (cubic) already used n_in / n_out, so only the phase and the pattern-table key change.
"""
import numpy as np
from chancelm.upscale import ChanceScale, resize, to_ycc, from_ycc


def src_pos(n_out: int, n_in: int) -> np.ndarray:
    return (np.arange(n_out) + 0.5) * (n_in / n_out) - 0.5


def nearest_phase(n_out: int, n_in: int, nph: int = 2):
    """nearest input pixel and phase bin (nph = 2: the bit d >= 0; nph > 2: finer bins of d, experiment only)."""
    s = src_pos(n_out, n_in)
    n = np.floor(s + 0.5)
    return np.clip(n, 0, n_in - 1).astype(int), np.clip(np.floor((s - n + 0.5) * nph), 0, nph - 1).astype(int)


def srgb_enc(x):  # x 0..1
    x = np.clip(x, 0, 1)
    return np.where(x <= 0.0031308, 12.92 * x, 1.055 * np.power(x, 1 / 2.4) - 0.055)


def srgb_dec(x):
    x = np.clip(x, 0, 1)
    return np.where(x <= 0.04045, x / 12.92, np.power((x + 0.055) / 1.055, 2.4))


class CSRatio(ChanceScale):
    """Same model files as ChanceScale (x2 trained); works at any ratio >= 1."""

    def _hash(self, y: np.ndarray, in_hw=None) -> np.ndarray:
        h, w = y.shape
        if in_hw is None:
            in_hw = (h // self.s, w // self.s)
        base = super()._hash(y).reshape(h, w)
        tb = base // (self.s * self.s)
        q = self.s  # phases per axis (2 shipped)
        _, py = nearest_phase(h, in_hw[0], q)
        _, px = nearest_phase(w, in_hw[1], q)
        ph = py[:, None] * q + px[None, :]
        return (tb * q * q + ph).ravel()

    def _lut_keys_r(self, lr: np.ndarray, H: int, W: int) -> np.ndarray:
        h, w = lr.shape
        p = np.pad(lr, 1, mode="edge")
        kk = np.zeros((h, w), np.int64)
        nq = len(self.LUT_Q) + 1
        for dy, dx in self.LUT_OFF:
            kk = kk * nq + np.digitize(p[1 + dy : 1 + dy + h, 1 + dx : 1 + dx + w] - lr, self.LUT_Q)
        ny, py = nearest_phase(H, h, 2)
        nx, px = nearest_phase(W, w, 2)
        return kk[ny][:, nx] * 4 + (py[:, None] * 2 + px[None, :])

    def upscale_y_r(self, lr_y, H, W, lut=True):
        base = resize(lr_y, H, W, self.base_kind)
        key = self._hash(base, lr_y.shape)
        out = np.einsum("ij,ij->i", self._patches(base), self.filters[key]).reshape(H, W)
        if lut and self.lut is not None:
            out = out + self.lut[self._lut_keys_r(lr_y, H, W)]
        return out

    def upscale_r(self, lr_rgb, H, W, in_mode=0, lut=True):
        x = lr_rgb.astype(np.float64)
        if in_mode == 1:
            x = srgb_enc(x / 255.0) * 255.0
        ycc = to_ycc(x)
        out = resize(ycc, H, W, "cubic")
        out[..., 0] = self.upscale_y_r(ycc[..., 0], H, W, lut)
        out = np.clip(from_ycc(out), 0, 255)
        if in_mode == 1:
            out = srgb_dec(out / 255.0) * 255.0
        return out
