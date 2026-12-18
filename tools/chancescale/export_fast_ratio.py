"""Pack a fast-ratio model (fastratio/train_fr.py output) for shaders/chancescale/chancescale_fast_ratio.hlsl.

    python tools/chancescale/export_fast_ratio.py model.npz chancescale_fast.csfr [--hash]
    python tools/chancescale/export_model.py model.npz chancescale_fast.csfr --format fast_ratio [--hash]   (same thing)

File layout "CSFR" (little endian):
    char[4]  magic "CSFR"
    u32      version (1; 2 when --hash: the same, then the 32-byte BLAKE3 of everything before it)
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
    u8[32]   BLAKE3 of all of the above (version 2 only; needs `pip install blake3`)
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


def export(src: str, dst: str, hashed: bool = False) -> None:
    d = np.load(src)
    s, p, na, ns, nc = (int(v) for v in d["cfg"])
    assert p == 3, "fast_ratio is the 3x3 model"
    assert 1 <= na <= 64 and 1 <= ns <= 16 and 1 <= nc <= 16 and na * ns * nc <= 72, "bucket counts (at most 72 buckets: the constant buffer)"
    se, ce = d["str_edges"].astype(np.float32), d["coh_edges"].astype(np.float32)
    assert len(se) <= 4 and len(ce) <= 4
    assert len(se) < ns and len(ce) < nc, "more edges than buckets"
    se4 = np.zeros(4, np.float32); se4[: len(se)] = se
    ce4 = np.zeros(4, np.float32); ce4[: len(ce)] = ce
    filt = np.asarray(d["filters"], np.float32)
    assert filt.size == na * ns * nc * 4 * 9, "filters: buckets x 4 phases x 9 taps"
    words = pack_table(filt.reshape(-1, 9))
    lut = d["lut"].astype(np.float32).ravel()
    assert lut.size in (0, 5**8 * 4), "pattern table: 5^8 keys x 4 phases, or none"
    rr = d["ratio_range"].astype(np.float32) if "ratio_range" in d.files else np.array([1.3, 2.7], np.float32)
    assert rr.shape == (2,) and rr[0] < rr[1]
    assert np.isfinite(filt).all() and np.isfinite(lut).all() and np.isfinite(se).all() and np.isfinite(ce).all() and np.isfinite(rr).all()
    body = b"CSFR" + struct.pack("<I8I", 2 if hashed else 1, 2, p, na, ns, nc, len(se), len(ce), int(lut.size > 0))
    body += se4.tobytes() + ce4.tobytes() + rr.tobytes()
    body += struct.pack("<2I", words.size, lut.size)
    body += words.tobytes() + lut.tobytes()
    if hashed:
        import blake3  # pip install blake3

        body += blake3.blake3(body).digest()
    with open(dst, "wb") as f:
        f.write(body)
    print(f"{dst}: {words.size} table words, {lut.size} lut floats, {len(body)} bytes, {'BLAKE3 trailer' if hashed else 'no hash'}")


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) != 2 or any(a != "--hash" for a in sys.argv[1:] if a.startswith("--")):
        sys.exit("usage: export_fast_ratio.py <model.npz> <out.csfr> [--hash]")
    export(args[0], args[1], "--hash" in sys.argv)
