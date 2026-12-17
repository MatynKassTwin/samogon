"""Pack a fast-ratio model (fastratio/train_fr.py output) for shaders/chancescale/chancescale_fast_ratio.hlsl.

    python tools/chancescale/export_fast_ratio.py model.npz out.csm
    python tools/chancescale/export_model.py model.npz out.csm --format fast_ratio     (same thing)

File layout "CSFR" (little endian):
    char[4]  magic "CSFR"
    u32      version (1)
    u32 x8   scale (2), patch (3), angles, strengths, coherences, n_strength_edges, n_coherence_edges, has_lut
    f32 x4   strength edges (unused 0)
    f32 x4   coherence edges (unused 0)
    f32 x2   trained ratio range lo, hi (use the filter only inside it, with a margin; below ~1.2 the shader's tile does not fit)
    u32 x2   n_table_words, n_lut_floats
    u32[]    filter table: for bucket b (0 .. angles*strengths*coherences-1), phase ph (0..3, = 2*bitY + bitX) a block of 8 uints
             at index (b * 4 + ph) * 8: halves 0..8 = the 3x3 taps row-major as IEEE half, two per uint (low half first),
             half 9..15 zero. As 2 uint4 per (b, ph): this is exactly the constant buffer Tab (binding 8, NB_MAX*8 uint4
             = 9216 bytes for 72 buckets) of the shader.
    f32[]    pattern table, 5^8 keys x 4 phases, index key * 4 + ph (the Lut buffer, binding 5)
Params constants: see the header of the shader (RatioX = OutW / InW, RatioY = OutH / InH, InMode 0/1).
The model is not committed (private data); do not commit .csm files.
"""
import struct
import sys

import numpy as np


def pack_table(filters: np.ndarray) -> np.ndarray:
    """filters (buckets*4, 9) -> uint32 (buckets*4*8)."""
    f = np.asarray(filters, np.float32).reshape(-1, 9)
    h = np.zeros((f.shape[0], 16), np.float16)
    h[:, :9] = f.astype(np.float16)
    return h.view(np.uint32).ravel()


def export(src: str, dst: str) -> None:
    d = np.load(src)
    s, p, na, ns, nc = (int(v) for v in d["cfg"])
    assert p == 3, "fast_ratio is the 3x3 model"
    se, ce = d["str_edges"].astype(np.float32), d["coh_edges"].astype(np.float32)
    assert len(se) <= 4 and len(ce) <= 4
    se4 = np.zeros(4, np.float32); se4[: len(se)] = se
    ce4 = np.zeros(4, np.float32); ce4[: len(ce)] = ce
    words = pack_table(d["filters"].reshape(-1, 9))
    lut = d["lut"].astype(np.float32).ravel()
    rr = d["ratio_range"].astype(np.float32) if "ratio_range" in d.files else np.array([1.3, 2.7], np.float32)
    with open(dst, "wb") as f:
        f.write(b"CSFR" + struct.pack("<I8I", 1, 2, p, na, ns, nc, len(se), len(ce), int(lut.size > 0)))
        f.write(se4.tobytes() + ce4.tobytes() + rr.tobytes())
        f.write(struct.pack("<2I", words.size, lut.size))
        f.write(words.tobytes() + lut.tobytes())
    print(f"{dst}: {words.size} table words, {lut.size} lut floats")


if __name__ == "__main__":
    export(sys.argv[1], sys.argv[2])
