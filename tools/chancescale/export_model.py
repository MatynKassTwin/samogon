"""Convert a ChanceLM ChanceScale model (.npz) to the flat binary that the engine uploads.

    python tools/chancescale/export_model.py chancescale_game.npz chancescale_game.csm

File layout (little endian):
    char[4]  magic "CHSC"
    u32      version (1)
    u32 x8   scale, patch, angles, strengths, coherences, n_strength_edges, n_coherence_edges, has_lut
    f32 x4   strength edges (unused entries 0)
    f32 x4   coherence edges (unused entries 0)
    u32 x2   n_filter_floats (buckets * patch * patch), n_lut_floats
    f32[]    filters, then f32[] lut
The values go to the shader as the Params constants, the Filters buffer and the Lut buffer.
Do not commit the model files: they are large and come from the private ChanceLM repository.
"""

import struct
import sys

import numpy as np


def pack_filters(filters: np.ndarray, mode: str) -> bytes:
    """filters: (buckets, 49). mode: f32 (stride 49), f4 (stride 52 floats, for float4 loads),
    half (stride 56 halves = 7 uint4, two halves per uint, low half first)."""
    f = np.asarray(filters, np.float32).reshape(-1, 49)
    if mode == "f32":
        return f.tobytes()
    if mode == "f4":
        return np.pad(f, ((0, 0), (0, 3))).tobytes()
    if mode == "half":
        h = np.pad(f, ((0, 0), (0, 7))).astype(np.float16)
        return h.tobytes()  # little endian: element 2k is the low half of uint k
    raise ValueError(mode)


def pack_lut(lut: np.ndarray, mode: str, scale: float | None = None) -> tuple[bytes, float]:
    """lut: 5^8*4 floats, index key*4+phase. mode: f32, half (4 halves per key), int8 (4 signed bytes per key,
    phase 0 in the lowest byte, value = byte * scale). Returns (bytes, scale)."""
    l = np.asarray(lut, np.float32).ravel()
    if mode == "f32":
        return l.tobytes(), 1.0
    if mode == "half":
        return l.astype(np.float16).tobytes(), 1.0
    if mode == "int8":
        sc = float(scale) if scale else float(np.abs(l).max()) / 127.0
        return np.clip(np.rint(l / sc), -127, 127).astype(np.int8).tobytes(), sc
    raise ValueError(mode)



MODES_F = {"f32": 0, "f4": 1, "half": 3}  # same numbers as FILT_MODE in chancescale_coef.hlsl (2 = f32 read by ByteAddressBuffer)
MODES_L = {"f32": 0, "half": 1, "int8": 2}  # same numbers as LUT_MODE


def main(src: str, dst: str, filt: str = "f32", lut_mode: str = "f32") -> None:
    d = np.load(src)
    s, p, na, ns, nc = (int(v) for v in d["cfg"])
    assert s == 2 and p == 7, "the shader supports scale 2 and a 7x7 patch"
    se, ce = d["str_edges"].astype(np.float32), d["coh_edges"].astype(np.float32)
    assert len(se) <= 4 and len(ce) <= 4
    assert d["filters"].size == na * ns * nc * s * s * p * p
    lut = d["lut"].astype(np.float32).ravel() if "lut" in d.files else np.zeros(0, np.float32)
    se4 = np.zeros(4, np.float32); se4[: len(se)] = se
    ce4 = np.zeros(4, np.float32); ce4[: len(ce)] = ce
    fb = pack_filters(d["filters"], filt)
    lb, lscale = pack_lut(lut, lut_mode) if lut.size else (b"", 1.0)
    packed = (filt, lut_mode) != ("f32", "f32")
    with open(dst, "wb") as f:
        # version 1: plain f32 arrays. version 2 (packed): same header, then u32 filter mode, u32 lut mode, f32 lut scale,
        # and the two sizes count BYTES, not floats.
        f.write(b"CHSC" + struct.pack("<I8I", 2 if packed else 1, s, p, na, ns, nc, len(se), len(ce), int(lut.size > 0)))
        f.write(se4.tobytes() + ce4.tobytes())
        if packed:
            f.write(struct.pack("<2If", MODES_F[filt], MODES_L[lut_mode], lscale))
            f.write(struct.pack("<2I", len(fb), len(lb)))
        else:
            f.write(struct.pack("<2I", len(fb) // 4, len(lb) // 4))
        f.write(fb + lb)
    print(f"{dst}: filters {filt} {len(fb)} bytes, lut {lut_mode} {len(lb)} bytes (scale {lscale:.5f})")


if __name__ == "__main__":
    import argparse

    ap = argparse.ArgumentParser()
    ap.add_argument("src"); ap.add_argument("dst")
    ap.add_argument("--filters", choices=list(MODES_F), default="f32", help="half: 38 percent faster CSApply in chancescale_coef.hlsl")
    ap.add_argument("--lut", choices=list(MODES_L), default="f32")
    a = ap.parse_args()
    main(a.src, a.dst, a.filters, a.lut)
