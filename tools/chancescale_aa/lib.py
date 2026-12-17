import sys, time
import numpy as np
sys.path.insert(0, "chancelm/src")
from chancelm.upscale import ChanceScale, downscale, resize, to_ycc

def psnr(x, y): return 10 * np.log10(255**2 / np.mean((np.clip(x, 0, 255) - y) ** 2))
Y = lambda a: to_ycc(a)[..., 0]

def srgb_dec(x):  # display 0..255 -> linear light 0..255
    v = np.clip(x, 0, 255) / 255.0
    return 255.0 * np.where(v <= 0.04045, v / 12.92, ((v + 0.055) / 1.055) ** 2.4)
def srgb_enc(x):  # linear light 0..255 -> display 0..255
    v = np.clip(x, 0, 255) / 255.0
    return 255.0 * np.where(v <= 0.0031308, v * 12.92, 1.055 * v ** (1 / 2.4) - 0.055)
def sq_enc(x): return 255.0 * np.sqrt(np.clip(x, 0, 255) / 255.0)  # cheap gamma 2.0
def sq_dec(x): return 255.0 * (np.clip(x, 0, 255) / 255.0) ** 2

def load(name):
    d = np.load(f"data/aa_{name}.npz")
    return [a.astype(np.float64) for a in d["clean"]], [a.astype(np.float64) for a in d["lr"]]

def train(trh, trl, lr_aug=None, seed=0, nlut=True):
    """trh/trl lists of HR/LR rgb (float 0..255). Same recipe as the lab AA model."""
    m = ChanceScale(2, 7, 16, 5, 3)
    m.calibrate([Y(h) for h in trh])
    for h, l in zip(trh, trl): m.add(Y(h), Y(l))
    m.solve()
    if nlut: m.fit_lut([Y(h) for h in trh], lr_ys=[Y(l) for l in trl])
    return m

def lanczos(l): return np.clip(resize(l, 2 * l.shape[0], 2 * l.shape[1], "lanczos"), 0, 255)
def cubic(l): return np.clip(resize(l, 2 * l.shape[0], 2 * l.shape[1], "cubic"), 0, 255)
