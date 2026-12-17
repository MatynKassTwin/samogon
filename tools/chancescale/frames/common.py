"""Shared helpers: frame loading, low-res input, resamplers, PSNR/SSIM (luma, window 7)."""
import pathlib
import numpy as np
import pngio
from chancelm_upscale import resize, to_ycc


def uniform_filter(z, size):
    """Mean over a box (numpy only, zero padding outside; size int or (rows, cols))."""
    ky, kx = (size, size) if isinstance(size, int) else size
    for ax, k in ((0, ky), (1, kx)):
        p = np.pad(z, [(k // 2, k - 1 - k // 2) if i == ax else (0, 0) for i in range(z.ndim)])
        c = np.cumsum(p, ax, dtype=np.float64)
        c = np.concatenate([np.zeros_like(np.take(c, [0], ax)), c], ax)
        z = (np.take(c, range(k, c.shape[ax]), ax) - np.take(c, range(0, c.shape[ax] - k), ax)) / k
    return z



def list_frames(folder, every=1):
    fs = sorted(p for p in pathlib.Path(folder).iterdir() if p.suffix.lower() == ".png")
    return fs[::every]


def load_png(path):
    """RGB uint8 -> float64 (h, w, 3), 0..255; width/height cropped to even numbers."""
    a = pngio.imread(path).astype(np.float64)
    return a[: a.shape[0] // 2 * 2, : a.shape[1] // 2 * 2]


def make_lr(truth, factor=2.0, mode="box"):
    """Low-res input from a full-res frame, quantised to 8 bit like a real capture.
    factor 2 : exact 2x2 box average (mode box) or every second pixel (mode aliased).
    factor 1.5: area average (non-integer window, pngio.resize_area) to round(size/1.5); aliased = nearest sample."""
    h, w = truth.shape[:2]
    if factor == 2 and mode == "box":
        lr = truth.reshape(h // 2, 2, w // 2, 2, 3).mean((1, 3))
    elif factor == 2 and mode == "aliased":
        lr = truth[::2, ::2]
    else:  # factor 1.5 (area average with a non-integer window) or its aliased variant (nearest sample)
        nh, nw = round(h / factor), round(w / factor)
        if mode == "box":
            lr = pngio.resize_area(truth, nh, nw)
        else:
            lr = truth[np.minimum((np.arange(nh) * factor).astype(int), h - 1)][:, np.minimum((np.arange(nw) * factor).astype(int), w - 1)]
    return np.clip(np.rint(lr), 0, 255)


def fit_to(img, h, w):
    """Lanczos-3 resample of an RGB float picture to (h, w); used only when sizes differ (factor 1.5)."""
    return img if img.shape[:2] == (h, w) else resize(img, h, w, "lanczos")


def lanczos(lr, h, w):
    return resize(lr, h, w, "lanczos")


def bicubic(lr, h, w):
    return resize(lr, h, w, "cubic")


def luma(rgb):
    return to_ycc(rgb)[..., 0]


def psnr(x, y):
    x = np.clip(np.rint(x), 0, 255)  # compare the 8 bit picture a player would see
    return 10 * np.log10(255.0**2 / max(np.mean((x - y) ** 2), 1e-12))


def ssim(x, y, win=7):
    """SSIM of the luma (Wang et al., uniform window 7, K1=.01, K2=.03, L=255), mean over the map."""
    a, b = luma(np.clip(np.rint(x), 0, 255)), luma(y)
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    n = win * win; cov = n / (n - 1)
    f = lambda z: uniform_filter(z, win)  # noqa: E731
    ma, mb = f(a), f(b)
    va, vb, vab = cov * (f(a * a) - ma * ma), cov * (f(b * b) - mb * mb), cov * (f(a * b) - ma * mb)
    s = ((2 * ma * mb + c1) * (2 * vab + c2)) / ((ma * ma + mb * mb + c1) * (va + vb + c2))
    r = win // 2
    return float(s[r:-r, r:-r].mean())


def edge_crop(truth, cw, ch):
    """(x, y) of the cw x ch window with the highest sum of gradient magnitude of the luma."""
    y = luma(truth)
    gy, gx = np.gradient(y)
    e = uniform_filter(np.hypot(gx, gy), (ch, cw))
    r = e[ch // 2 : e.shape[0] - ch // 2, cw // 2 : e.shape[1] - cw // 2]
    iy, ix = np.unravel_index(np.argmax(r), r.shape)
    return int(ix), int(iy)
