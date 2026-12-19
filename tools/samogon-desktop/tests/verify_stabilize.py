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


def check_flashes(w):
    at = W * 9 + 12
    base = [gray(.5)] * N
    depth = [.25] * N
    still = [(0., 0.)] * N

    def draw(pixels, prev=base, motion=still, flags=3, z=depth):
        return w.apply(pixels, z, motion, prev, reuse=flags, strength=.44)

    for spike in (gray(10.), gray(2500.), (2., .1, 1.8, .5), (0., .1, 1., .5), (.7, 1.6, .05, .5)):
        pixels = base.copy()
        pixels[at] = spike
        assert draw(pixels, flags=2) == draw(pixels, flags=0), "reset"
        plain = draw(pixels, flags=1)
        assert max(abs(c - .5) for c in plain[at][:3]) > .3, (spike, plain[at])
        once = draw(pixels)
        assert all(abs(c - .5) < .122 for c in once[at][:3]), once[at]
        assert once[at - 1] == base[0] and once[at + 1] == base[0]
        assert abs(once[at][3] - .5) < .001
        # A persistent point light must come back. A transient should not
        # leave a visible afterimage in its place.
        twice = draw(pixels, prev=once)
        assert twice == draw(pixels, prev=once, flags=1), (spike, twice[at])
        third = draw(pixels, prev=twice)
        assert max(abs(c - .5) for c in third[at][:3]) > .4, (spike, third[at])
        assert max(abs(c - .5) for c in draw(base, prev=once)[at][:3]) < .02
        assert draw(pixels, prev=[gray(.5, .15)] * N)[at][:3] == draw(pixels, flags=0)[at][:3]
        moving = [(6., 0.)] * N
        assert draw(pixels, motion=moving) == draw(pixels, motion=moving, flags=1)
        # Neighbours, a depth discontinuity, camera cuts and screen edges
        # disqualify an isolated-spike decision.
        pixels[at + 1] = spike
        assert draw(pixels) == draw(pixels, flags=1)
        edge = base.copy()
        edge[W] = spike
        assert draw(edge) == draw(edge, flags=1)

    black = [gray(0.)] * N
    pixels = black.copy()
    pixels[at] = gray(2.)
    first = draw(pixels, prev=black)
    assert 0 < first[at][0] < .01
    assert draw(pixels, prev=first)[at][0] == 2.
    # Reject unreliable data: an extreme neighbour outside the image,
    # an invalid vector, mixed-depth history, a new patch of light, or
    # a sharp foreground edge must not receive the flash-specific clamp.
    pixels = base.copy()
    pixels[at] = gray(20.)
    mixed = base.copy()
    mixed[at + 1] = gray(.3, .8)
    for args in (dict(prev=[gray(.1)] * N), dict(z=[math.nan] * N),
                 dict(motion=[(math.nan, 0.)] * N),
                 dict(motion=[(.35, 0.)] * N, prev=mixed)):
        assert draw(pixels, **args) == draw(pixels, flags=1, **args)
    for extra in (gray(.15), gray(.83), gray(math.inf), gray(math.nan), gray(50.)):
        edge = pixels.copy()
        edge[at - W] = extra
        assert draw(edge)[at] == draw(edge, flags=1)[at]
    for uniform in (gray(.2), gray(.6), gray(50.), (30., .2, 1., .5)):
        assert draw([uniform] * N) == draw([uniform] * N, flags=1)
    print("PASS isolated white/colour flashes, persistent lights, recovery, motion, borders and cuts")


def check_blocks(w):
    base = [gray(.125)] * N
    still = [(0., 0.)] * N
    at = W * 9 + 12
    block = [at, at + 1, at + W, at + W + 1]
    depth = [.25] * N

    def draw(pix, prev=base, motion=still, zn=depth, reuse=3, inverted=1):
        return w.apply(pix, zn, motion, prev, reuse=reuse, strength=.44, inverted=inverted)

    for spike in [(0., 8., 0., .5), (8., 0., 8., .5), gray(50.), (7., .6, .1, .5)]:
        pix = base.copy()
        for i in block:
            pix[i] = spike
        once = draw(pix)
        assert all(max(abs(c - .125) for c in once[i][:3]) < .033 for i in block), [once[i] for i in block]
        assert all(p == base[i] for i, p in enumerate(once) if i not in block)
        assert draw(pix, prev=once) == draw(pix, prev=once, reuse=1)
        assert all(max(abs(c - .125) for c in draw(base, prev=once)[i][:3]) < .01 for i in block)
        assert draw(pix, zn=[.75] * N, inverted=0) == once
        # Reject a camera cut, invalid reprojection, motion or mixed depths.
        assert draw(pix, reuse=2) == draw(pix, reuse=0)
        for args in (dict(prev=[gray(.125, .04)] * N), dict(motion=[(7., 0.)] * N)):
            assert draw(pix, **args) == draw(pix, reuse=1, **args)
        for bad in [at - W, at + 1, at + W + 2]:
            z = depth.copy()
            z[bad] = .03125
            assert draw(pix, zn=z) == draw(pix, zn=z, reuse=1)
        # 2x3 neon, 3x2 patch, a line and border blocks must survive.
        for patch in (block + [at + 2, at + 2 + W], block + [at + 2 * W, at + 2 * W + 1],
                      [at + j * W for j in range(6)], [at + j for j in range(5)],
                      [1, 2, W+1, W+2], [i - 8 * W for i in block]):
            wide = base.copy()
            for i in patch:
                wide[i] = spike
            assert draw(wide) == draw(wide, reuse=1), patch
    print("PASS 2x2 colour blocks, persistent lights, input depth, broad highlights and edges")


def main():
    w = Stabilize()
    try:
        w.setup_filter((ROOT / "samogon_hdr.hlsl").read_text() + "\n" + (ROOT / "stabilize.hlsl").read_text())
        check_filter(w)
        check_flashes(w)
        check_blocks(w)
    finally:
        w.close()


if __name__ == "__main__":
    main()
