"""CPU WARP checks for the two desktop upscalers and corrupt FP16 input.
Pass --model path/to/chancescale_fast.csfr from a local installation.
"""
import argparse
import ctypes as C
import math
import struct
from ctypes import c_void_p as P, c_uint as U, c_int as I, byref
from pathlib import Path

from verify_fast_hdr import Fast, Sub, vcall, check, compile_hlsl, test

ROOT = Path(__file__).resolve().parents[3]


class Cubic(Fast):
    def setup_cubic(self, source):
        source = "#define CSCubic main\n" + source
        compile_hlsl(source, b"cs_5_1")
        code = compile_hlsl(source)
        self.cs = self.create(18, (P, code), (C.c_size_t, len(code)), (P, None))

    def apply(self, mode, colors, size):
        wi, hi, wo, ho = size
        base = len(self.refs)
        cb = self.buffer(struct.pack("<4I", wo, ho, wi, hi))
        raw = b"".join(struct.pack("<4e", *rgb, 1) for rgb in colors)
        inp = self.tex(wi, hi, raw)
        srv = self.create(7, (P, inp), (P, None))
        dest = self.tex(wo, ho)
        uav = self.create(8, (P, dest), (P, None))
        self.call(69, (P, self.cs), (P, None), (U, 0))
        self.call(67, (U, 0), (U, 1), (P, byref(srv)))
        self.call(71, (U, 0), (U, 1), (P, byref(cb)))
        self.call(68, (U, 2), (U, 1), (P, byref(uav)), (P, None))
        self.call(41, (U, (wo + 15) // 16), (U, (ho + 15) // 16), (U, 1))
        self.call(68, (U, 2), (U, 1), (P, byref(P())), (P, None))
        stage = self.tex(wo, ho, staging=True)
        self.call(47, (P, stage), (P, dest))
        mapped = Sub()
        check(vcall(self.ctx, 14, I, (P, stage), (U, 0), (U, 1), (U, 0),
                    (P, byref(mapped))), "Map")
        out = []
        for j in range(ho):
            row = C.string_at(mapped.data + j * mapped.pitch, wo * 8)
            out.extend(struct.iter_unpack("<4e", row))
        self.call(15, (P, stage), (U, 0))
        for ref in reversed(self.refs[base:]):
            vcall(ref, 2, U)
        del self.refs[base:]
        return out


def check_corrupt(warp):
    size = 23, 19, 40, 35
    w, h, _, _ = size
    normal = (.25, .25, .25)
    for bad in [(math.nan, math.nan, math.nan), (math.inf, 0., -math.inf),
                (65504., 65504., 65504.), (64., 0., 64.)]:
        for pos in [0, 7 * w + 9, w * h - 1]:
            src = [normal] * (w * h)
            src[pos] = bad
            out = warp.apply(2, src, size)
            assert all(p[3] == 1 and all(math.isfinite(x) and abs(x - .25) < .02 for x in p[:3])
                       for p in out), (bad, pos)
    for normal in [(65504., 4096., 32.), (64., 0., 64.), (16., 16., 16.)]:
        out = warp.apply(2, [normal] * (w * h), size)
        assert all(abs(q - a) <= max(.01, .003 * a)
                   for p in out for q, a in zip(p, normal)), normal


def check_colour(cubic):
    # Output x=2 samples at 1.375. The outer green samples used to turn
    # a neutral edge purple. Check both orientations and more than one hue.
    dark, light = (0.,) * 3, (1.,) * 3
    for tint in ((0., 8., 0.), (6., 0., 6.), (0., 0., 7.), (16., 16., 0.)):
        for vertical in [False, True]:
            for k in (0.25, 1.0, 4.0):
                src = [tuple(k * v for v in (tint, light, dark, tint)[y if vertical else x])
                       for y in range(4) for x in range(4)]
                # Padding the input to six and output to eight keeps 0.75
                # as the exact step independent of the other dimension.
                if vertical:
                    buf = src + [src[-1]] * 8
                    out = cubic.apply(2, buf, (4, 6, 4, 8))
                    edge = out[2 * 4 + 1]
                else:
                    buf = [sample for j in range(4) for sample in src[j*4:j*4+4] + [src[j*4 + 3]] * 2]
                    out = cubic.apply(2, buf, (6, 4, 8, 4))
                    edge = out[8 + 2]
                assert max(abs(c - k * .625) for c in edge[:3]) < .002, (tint, vertical, k, edge)
                assert edge[3] == 1.
    # No desaturation for 1:1, including ramps, coloured signs and black.
    src = [(i / 16., (i % 3) * .75, (i % 5) * 4.) for i in range(23 * 19)]
    out = cubic.apply(2, src, (23, 19, 23, 19))
    assert all(v[:3] == rgb for v, rgb in zip(out, src))
    print("PASS 24 tinted HDR edges and 437 identity pixels")


def check_tiles(cubic):
    def weights(t):
        return [.5 * (2*t*t - t - t**3), .5 * (2 - 5*t*t + 3*t**3),
                .5 * (t + 4*t*t - 3*t**3), .5 * (t**3 - t*t)]

    count = 0
    for size in [(1, 1, 3, 3), (16, 16, 16, 16), (21, 22, 23, 24), (31, 32, 63, 64),
                 (16, 17, 47, 49), (32, 32, 64, 64), (48, 36, 57, 47), (191, 3, 192, 4)]:
        wi, hi, wo, ho = size
        raw = [(((x ^ y) % 17) / 16,) * 3 for y in range(hi) for x in range(wi)]
        result = cubic.apply(2, raw, size)
        for i, pixel in enumerate(result):
            sx, sy = (i % wo + .5) * wi / wo - .5, (i // wo + .5) * hi / ho - .5
            bx, by = math.floor(sx), math.floor(sy)
            xx, yy = weights(sx - bx), weights(sy - by)
            def value(x, y):
                iy = max(0, min(hi - 1, by + y - 1))
                ix = max(0, min(wi - 1, bx + x - 1))
                return raw[iy * wi + ix][0]
            box = [value(x, y) for y in [1, 2] for x in [1, 2]]
            filtered = sum(value(x, y) * xx[x] * yy[y] for x in range(4) for y in range(4))
            expected = max(min(box), min(max(box), filtered))
            assert max(abs(p - expected) for p in pixel[:3]) < .0012, (size, i, expected, pixel)
            count += 1
    print("PASS cubic reference pixels", count)


if __name__ == "__main__":
    cli = argparse.ArgumentParser()
    cli.add_argument("--root", type=Path, default=ROOT)
    cli.add_argument("--model", type=Path, required=True)
    opt = cli.parse_args()
    base = opt.root / "crates/larp-gpu/src"
    common = (base / "samogon_hdr.hlsl").read_text(encoding="utf-8-sig") + "\n"
    driver = Cubic()
    try:
        driver.setup_cubic(common + (base / "chancescale_cubic.hlsl").read_text(encoding="utf-8-sig"))
        check_tiles(driver)
        check_colour(driver)
        check_corrupt(driver)
    finally:
        driver.close()
    driver = Fast()
    try:
        fast = opt.root / "shaders/chancescale/chancescale_fast_ratio.hlsl"
        driver.setup_fast(common + "#define SAMOGON_HDR_FAST 1\n" + fast.read_text(encoding="utf-8-sig"), opt.model)
        check_corrupt(driver)
        for size in [(40, 30, 50, 38), (40, 30, 96, 72)]:
            test(driver, 2, True, size)
    finally:
        driver.close()
    print("PASS corrupt texels, real lights, HDR colours and edges")
