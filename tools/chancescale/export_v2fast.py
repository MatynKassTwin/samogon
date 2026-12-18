"""Pack the V2-FAST model (3x3 patch, 8 angles, 3x3 buckets, tensor hash at input resolution, pattern table)
for shaders/chancescale/chancescale_v2fast.hlsl.

    python tools/chancescale/export_v2fast.py m_p3a8low3.npz out.csm [--filters half|float]

Layout of the filter table in the shader (bucket-major, so one thread reads all 4 output phases of its input pixel):
  float: 36 floats per bucket = 4 phases x 3x3 taps (phase = (y%2)*2 + x%2, taps row-major)   -> 9 float4
  half : the same 36 values as IEEE half, two per uint (low first), padded to 20 uints per bucket -> 5 uint4
File (little endian): "CSV2", u32 version 3, u32 x8 (scale, patch, angles, strengths, coherences, n_str_edges,
n_coh_edges, has_lut), f32 x4 str edges, f32 x4 coh edges, u32 filter_mode (0 float, 1 half), u32 n_filter_words,
u32 n_lut_floats, then the filter words and the float lut (5^8 keys x 4 phases).
Do not commit model files.
"""
import struct
import sys

import numpy as np


def pack_filters(filters: np.ndarray, mode: str = "half") -> np.ndarray:
    """filters: (buckets*4, 9) float, rows ordered bucket*4 + phase. Returns float32 (float mode) or uint32 (half)."""
    nb = filters.shape[0] // 4
    f = np.asarray(filters, np.float32).reshape(nb, 36)
    if mode == "float":
        return f.ravel()
    h = np.zeros((nb, 40), np.float16)
    h[:, :36] = f.astype(np.float16)
    return h.view(np.uint32).ravel()


def main(src: str, dst: str, mode: str = "half") -> None:
    d = np.load(src)
    s, p, na, ns, nc = (int(v) for v in d["cfg"])
    assert s == 2 and p == 3, "V2-FAST is the 3x3 model"
    se, ce = d["str_edges"].astype(np.float32), d["coh_edges"].astype(np.float32)
    se4 = np.zeros(4, np.float32); se4[: len(se)] = se
    ce4 = np.zeros(4, np.float32); ce4[: len(ce)] = ce
    words = pack_filters(d["filters"].reshape(-1, 9), mode)
    lut = d["lut"].astype(np.float32).ravel()
    with open(dst, "wb") as f:
        f.write(b"CSV2" + struct.pack("<I8I", 3, s, p, na, ns, nc, len(se), len(ce), 1))
        f.write(se4.tobytes() + ce4.tobytes())
        f.write(struct.pack("<3I", 1 if mode == "half" else 0, words.size, lut.size))
        f.write(words.tobytes() + lut.tobytes())
    print(f"{dst}: {words.size} filter words ({mode}), {lut.size} lut floats")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[4] if len(sys.argv) > 4 else "half")
