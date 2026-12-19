"""Exercise ChanceScale input history with CPU WARP and real FP16 textures."""
import math
import struct
from ctypes import c_void_p as P, c_uint as U, c_int as I, c_size_t, byref, string_at
from pathlib import Path

from verify_fast_hdr import Fast, Sub, vcall, check, compile_hlsl

ROOT = Path(__file__).resolve().parents[3] / "crates/larp-gpu/src"
W, H = 47, 25
N = W * H


class Stabilize(Fast):
    def setup_filter(self, source):
        src = "#define Stabilize main\n" + source
        print("cs_5_1 bytes", len(compile_hlsl(src, b"cs_5_1")))
        shader = compile_hlsl(src)
        self.cs = self.create(18, (P, shader), (c_size_t, len(shader)), (P, None))

    def apply(self, color, depth, motion, history, reuse=1, inverted=1, strength=.7, scale=(1., 1.), exposure=1.):
        base = len(self.refs)
        cb = self.buffer(struct.pack("<2I3fIfI", W, H, *scale, strength, inverted, exposure, reuse))
        srvs = []
        for pixels in (color, [(z, 0, 0, 0) for z in depth],
                       [(x, y, 0, 0) for x, y in motion], history):
            assert len(pixels) == N
            raw = b"".join(struct.pack("<4e", *p) for p in pixels)
            srvs.append(self.create(7, (P, self.tex(W, H, raw)), (P, None)))
        dest = self.tex(W, H)
        uav = self.create(8, (P, dest), (P, None))
        self.call(69, (P, self.cs), (P, None), (U, 0))
        self.call(67, (U, 0), (U, 4), (P, (P * 4)(*srvs)))
        self.call(71, (U, 0), (U, 1), (P, byref(cb)))
        self.call(68, (U, 0), (U, 1), (P, byref(uav)), (P, None))
        self.call(41, (U, (W + 7) // 8), (U, (H + 7) // 8), (U, 1))
        self.call(68, (U, 0), (U, 1), (P, byref(P())), (P, None))
        self.call(67, (U, 0), (U, 4), (P, (P * 4)()))
        stage = self.tex(W, H, staging=True)
        self.call(47, (P, stage), (P, dest))
        mapped = Sub()
        check(vcall(self.ctx, 14, I, (P, stage), (U, 0), (U, 1), (U, 0),
                    (P, byref(mapped))), "Map")
        out = []
        for j in range(H):
            row = string_at(mapped.data + j * mapped.pitch, W * 8)
            out.extend(struct.iter_unpack("<4e", row))
        self.call(15, (P, stage), (U, 0))
        for ref in reversed(self.refs[base:]):
            vcall(ref, 2, U)
        del self.refs[base:]
        assert all(math.isfinite(x) for p in out for x in p)
        return out


def gray(value, z=.5):
    return value, value, value, z


def check_filter(w):
    # A reset, cuts, invalid vectors, fast pans, and out-of-range history
    # should never show the previous scene.
    d = [.25] * N
    still = [(0., 0.)] * N
    gray50 = [gray(.5)] * N
    gray40 = [gray(.4)] * N
    changing = [gray(.4 if i % 2 else .6) for i in range(N)]
    first = w.apply(changing, d, still, gray50, reuse=0)
    assert max(abs(p[0] - c[0]) for p, c in zip(first, changing)) < .001
    for v in [(48., 0.), (0., -26.), (math.nan, 0.), (0., math.inf)]:
        assert w.apply(changing, d, [v] * N, gray50) == first
    assert w.apply(changing, [.17] * N, still, gray50)[42][:3] == first[42][:3]
    assert w.apply(changing, d, still, [gray(.5, -1)] * N) == first
    assert w.apply(changing, d, still, [gray(math.inf)] * N) == first
    assert w.apply(changing, d, still, [gray(.01)] * N) == first
    scaled = w.apply(gray50, [.75] * N, still, gray40, inverted=0, exposure=1.25)
    assert max(abs(p[0] - .5) for p in scaled) < .001 and all(p[3] == .5 for p in scaled), scaled[0]
    # Alternating screen-door noise. Preserve the mean and reduce variance.
    hist = first
    for i in range(10):
        current = changing if i % 2 else [gray(1 - p[0]) for p in changing]
        hist = w.apply(current, d, still, hist)
    avg = sum(p[0] for p in hist) / N
    assert abs(avg - .5) < .002 and max(abs(p[0] - .5) for p in hist) < .027
    # Reprojection with explicit sign, fractional position and a foreground
    # discontinuity. Reject the foreign tap before mixing the two values.
    at = 9 * W + 12
    a = gray50.copy()
    a[at - 1], a[at + 1] = gray(.3), gray(.7)
    h = gray40.copy()
    h[at - 3], h[at - 2] = gray(.6), gray(.4, .9)
    b = w.apply(a, d, [(-.5, 0.)] * N, h, scale=(5., 1.))
    assert .520 < b[at][0] < .530, b[at]
    assert b[0] == gray50[0] and b[W] == gray50[0]
    # An extreme spike should neither persist nor spread to its neighbours.
    for bad in [(math.nan, 0., math.inf, 1.), gray(65504.), (128., 0., 128., 1.)]:
        a = gray50.copy()
        a[at] = bad
        assert w.apply(a, d, still, gray50) == gray50
    assert w.apply([gray(30.)] * N, d, still, [gray(30.)] * N) == [gray(30.)] * N
    assert w.apply(gray50, [math.nan] * N, still, gray40) == [gray(.5, -1.)] * N
    print("PASS reset, reprojection, depth discontinuity, HDR, borders, motion and flicker")


def main():
    w = Stabilize()
    try:
        w.setup_filter((ROOT / "samogon_hdr.hlsl").read_text() + "\n" + (ROOT / "stabilize.hlsl").read_text())
        check_filter(w)
    finally:
        w.close()


if __name__ == "__main__":
    main()
