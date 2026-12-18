"""Synthetic test picture (copied from test_gpu.py)."""
import numpy as np


def test_image(h: int, w: int) -> np.ndarray:
    """Synthetic picture 0..255 with edges, thin lines, gradients and a little noise."""
    rng = np.random.default_rng(7)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    img = np.zeros((h, w, 3))
    img[..., 0] = 90 + 60 * np.sin(xx / 9.0) + 30 * np.cos(yy / 7.0)
    img[..., 1] = 110 + 50 * np.sin((xx + yy) / 13.0)
    img[..., 2] = 80 + 70 * np.cos(xx / 21.0)
    img[h // 4 : h // 2, w // 5 : w // 2] = (220, 40, 40)
    img[h // 2 : 3 * h // 4, w // 2 : 4 * w // 5] = (30, 200, 230)
    r2 = (xx - w * 0.7) ** 2 + (yy - h * 0.3) ** 2
    img[r2 < (h * 0.18) ** 2] = (250, 250, 20)
    img[:, w // 3] = (255, 255, 255)  # one-pixel vertical line
    img[h // 8, :] = (10, 10, 10)  # one-pixel horizontal line
    img += rng.normal(0, 2.0, img.shape)
    return np.clip(img, 0, 255)
