"""Engine render-size rule (crates/larp-gpu/src/dlss.rs render_size, GRID 16) and area (box) resampling."""
import numpy as np

GRID = 16
PRESETS = {"0.5": 0.5, "0.58": 0.58, "2/3": 2 / 3}
OUTPUTS = {"720p": (1280, 720), "1080p": (1920, 1080), "1440p": (2560, 1440)}


def render_size(w, h, scale):
    s = float(np.float32(scale))
    def ax(o):
        lines = int(np.floor(o * s / GRID + 0.5))
        return max(min(lines, o // GRID), 1) * GRID
    return ax(w), ax(h)


def _area_matrix(n_out, n_in):
    m = np.zeros((n_out, n_in))
    r = n_in / n_out
    for i in range(n_out):
        a, b = i * r, (i + 1) * r
        j0, j1 = int(np.floor(a)), int(np.ceil(b))
        for j in range(j0, min(j1, n_in)):
            m[i, j] = max(0.0, min(b, j + 1) - max(a, j))
        m[i] /= m[i].sum()
    return m


def area_resize(img, h, w):
    """Exact box (area) average to (h, w); equals integer box downscale when sizes divide. (H, W) or (H, W, C)."""
    img = img.astype(np.float64)
    out = np.tensordot(_area_matrix(h, img.shape[0]), img, axes=(1, 0))
    out = np.moveaxis(np.tensordot(_area_matrix(w, img.shape[1]), out, axes=(1, 1)), 0, 1)
    return out


def psnr(a, b):
    return 10 * np.log10(255.0**2 / np.mean((np.clip(a, 0, 255) - b) ** 2))
