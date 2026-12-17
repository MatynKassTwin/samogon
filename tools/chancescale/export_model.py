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


def main(src: str, dst: str) -> None:
    d = np.load(src)
    s, p, na, ns, nc = (int(v) for v in d["cfg"])
    assert s == 2 and p == 7, "the shader supports scale 2 and a 7x7 patch"
    se, ce = d["str_edges"].astype(np.float32), d["coh_edges"].astype(np.float32)
    assert len(se) <= 4 and len(ce) <= 4
    filters = d["filters"].astype(np.float32).ravel()
    assert filters.size == na * ns * nc * s * s * p * p
    lut = d["lut"].astype(np.float32).ravel() if "lut" in d.files else np.zeros(0, np.float32)
    se4 = np.zeros(4, np.float32); se4[: len(se)] = se
    ce4 = np.zeros(4, np.float32); ce4[: len(ce)] = ce
    with open(dst, "wb") as f:
        f.write(b"CHSC" + struct.pack("<I8I", 1, s, p, na, ns, nc, len(se), len(ce), int(lut.size > 0)))
        f.write(se4.tobytes() + ce4.tobytes())
        f.write(struct.pack("<2I", filters.size, lut.size))
        f.write(filters.tobytes() + lut.tobytes())
    print(f"{dst}: {filters.size} filter floats, {lut.size} lut floats")


if __name__ == "__main__":
    if "--format" in sys.argv and sys.argv[sys.argv.index("--format") + 1] == "fast_ratio":
        sys.path.insert(0, __import__("os").path.dirname(__import__("os").path.abspath(__file__)))
        from export_fast_ratio import export  # small mixed-ratio model, see export_fast_ratio.py

        export(sys.argv[1], sys.argv[2])
    else:
        main(*sys.argv[1:3])
