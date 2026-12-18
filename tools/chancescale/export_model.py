"""Convert a ChanceLM ChanceScale model (.npz) to the flat binary that the engine uploads.

    python tools/chancescale/export_model.py m_mixed2.npz chancescale.csm [--hash]
    python tools/chancescale/export_model.py m_fr.npz chancescale_fast.csfr --format fast_ratio [--hash]

The engine (`crates/larp-gpu/src/chancescale.rs`) looks for `chancescale.csm` in a `chancescale` folder beside
larp.exe, or at `LARP_CHANCESCALE_PATH` (the file or its folder). Use a model trained on mixed ratios
(`tools/chancescale/ratio/train_ratio.py`, e.g. m_mixed2.npz): the engine runs it at ratios 1.3 to 2.7, where the x2
model is far worse than Lanczos. Both kinds of .npz export the same way.

File layout (little endian):
    char[4]  magic "CHSC"
    u32      version (1; 2 when --hash: the same, then the 32-byte BLAKE3 hash of everything before it)
    u32 x8   scale, patch, angles, strengths, coherences, n_strength_edges, n_coherence_edges, has_lut
    f32 x4   strength edges (unused entries 0)
    f32 x4   coherence edges (unused entries 0)
    u32 x2   n_filter_floats (buckets * patch * patch), n_lut_floats
    f32[]    filters, then f32[] lut
    u8[32]   BLAKE3 of all of the above (version 2 only; needs `pip install blake3`)
The values go to the shader as the Params constants, the Filters buffer and the Lut buffer.
Do not commit the model files: they are large and come from the private ChanceLM repository.
"""

import os
import struct
import sys

import numpy as np


def main(src: str, dst: str, hashed: bool = False) -> None:
    d = np.load(src)
    s, p, na, ns, nc = (int(v) for v in d["cfg"])
    assert s == 2 and p == 7, "the shader supports scale 2 and a 7x7 patch"
    assert 1 <= na <= 64 and 1 <= ns <= 16 and 1 <= nc <= 16, "bucket counts the engine accepts"
    se, ce = d["str_edges"].astype(np.float32), d["coh_edges"].astype(np.float32)
    assert len(se) <= 4 and len(ce) <= 4
    # The shader's bucket is the number of edges below the value, so it needs a bucket for each count.
    assert len(se) < ns and len(ce) < nc, "more edges than buckets"
    filters = d["filters"].astype(np.float32).ravel()
    assert filters.size == na * ns * nc * s * s * p * p
    lut = d["lut"].astype(np.float32).ravel() if "lut" in d.files else np.zeros(0, np.float32)
    assert lut.size in (0, 5**8 * s * s), "pattern table: 5^8 keys x 4 phases, or none"
    assert np.isfinite(filters).all() and np.isfinite(lut).all() and np.isfinite(se).all() and np.isfinite(ce).all()
    se4 = np.zeros(4, np.float32); se4[: len(se)] = se
    ce4 = np.zeros(4, np.float32); ce4[: len(ce)] = ce
    body = b"CHSC" + struct.pack("<I8I", 2 if hashed else 1, s, p, na, ns, nc, len(se), len(ce), int(lut.size > 0))
    body += se4.tobytes() + ce4.tobytes()
    body += struct.pack("<2I", filters.size, lut.size)
    body += filters.tobytes() + lut.tobytes()
    if hashed:
        import blake3  # pip install blake3

        body += blake3.blake3(body).digest()
    with open(dst, "wb") as f:
        f.write(body)
    print(f"{dst}: {filters.size} filter floats, {lut.size} lut floats, {len(body)} bytes, {'BLAKE3 trailer' if hashed else 'no hash'}")


if __name__ == "__main__":
    argv = sys.argv[1:]
    fmt = "chsc"
    if "--format" in argv:
        k = argv.index("--format")
        if k + 1 >= len(argv):
            sys.exit("--format needs a value (fast_ratio)")
        fmt = argv[k + 1]
        del argv[k : k + 2]
    args = [a for a in argv if not a.startswith("--")]
    flags = [a for a in argv if a.startswith("--")]
    if fmt not in ("chsc", "fast_ratio") or len(args) != 2 or any(f != "--hash" for f in flags):
        sys.exit("usage: export_model.py <model.npz> <out> [--hash] [--format fast_ratio]")
    if fmt == "fast_ratio":
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        from export_fast_ratio import export  # small mixed-ratio model, see export_fast_ratio.py

        export(args[0], args[1], "--hash" in flags)
    else:
        main(args[0], args[1], "--hash" in flags)
