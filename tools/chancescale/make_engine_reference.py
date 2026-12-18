"""Expected outputs for the engine's ChanceScale GPU test (crates/larp-gpu chancescale, the test that dispatches
CSFR on a real D3D12 device and reads the output back).

Writes, into the folder named by LARP_TEST_DATA (or argv[1]), per case NAME:
  NAME.in   input picture, raw uint8 RGBA, row-major (the title's UNORM8 input)
  NAME.exp  expected output, raw float32 little-endian RGB in 0..255 (the numpy reference, fp16 filters)
  NAME.txt  "in_w in_h out_w out_h" as text
Reference: wave3/ratiofast/tools/chancescale/fastratio/frmodel.py (FR.upscale_r, fp16 filters, mode 0) on the
source model models/ratiofast/m_r13_2.7.npz, byte-identical to models/engine-test/chancescale_fast.csfr.

  <venv python> -I tools/chancescale/make_engine_reference.py <folder>
"""
import os
import pathlib
import sys

import numpy as np

# Work folder with chancelm and models: env SAMOGON_WORK, default is a "samogon-work"
# folder next to the repository checkout.
ROOT = pathlib.Path(os.environ.get("SAMOGON_WORK") or pathlib.Path(__file__).resolve().parents[3] / "samogon-work")
if not (ROOT / "chancelm" / "src").is_dir():
    sys.exit(f"work folder not found: {ROOT} (set SAMOGON_WORK to the folder that holds chancelm/ and models/)")
sys.path.insert(0, str(ROOT / "chancelm" / "src"))
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "fastratio"))
sys.path.insert(0, str(HERE / "small"))
sys.path.insert(0, str(HERE / "ratio"))
from frmodel import FR  # noqa: E402

MODEL = ROOT / "models" / "ratiofast" / "m_r13_2.7.npz"
CASES = [
    ("x2", 160, 90, 320, 180),
    ("inexact", 160, 90, 318, 178),
    ("ratio_1_95", 160, 90, 312, 176),
]


def pattern(h, w, seed):
    """Deterministic picture: a gradient, hard edges, thin lines, a checker and noise."""
    rng = np.random.default_rng(seed)
    y, x = np.mgrid[0:h, 0:w].astype(np.float64)
    r = 255.0 * x / max(w - 1, 1)
    g = 255.0 * y / max(h - 1, 1)
    b = np.where(((x // 9) + (y // 7)) % 2 == 0, 40.0, 220.0)  # checker
    img = np.stack([r, g, b], axis=-1)
    img[h // 3 : h // 3 + 2, :, :] = 250.0  # horizontal line
    img[:, w // 2 : w // 2 + 1, :] = 10.0  # vertical line
    img[h // 2 :, : w // 3] = np.array([200.0, 30.0, 90.0])  # hard block edge
    img += rng.normal(0.0, 6.0, img.shape)  # noise
    return np.clip(np.round(img), 0, 255).astype(np.uint8)


def main():
    out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else os.environ["LARP_TEST_DATA"])
    out.mkdir(parents=True, exist_ok=True)
    m = FR.load(str(MODEL))
    for seed, (name, w, h, ow, oh) in enumerate(CASES, start=1):
        lr = pattern(h, w, seed)
        rgb_ref = m.upscale_r(lr.astype(np.float64), oh, ow, in_mode=0, lut=True, fp16=True, nbclamp=True)
        rgba = np.concatenate([lr, np.full((h, w, 1), 255, np.uint8)], axis=-1)
        (out / f"{name}.in").write_bytes(rgba.tobytes())
        (out / f"{name}.exp").write_bytes(rgb_ref.astype("<f4").tobytes())
        (out / f"{name}.txt").write_text(f"{w} {h} {ow} {oh}\n")
        print(name, rgb_ref.shape, float(rgb_ref.min()), float(rgb_ref.max()))


if __name__ == "__main__":
    main()
