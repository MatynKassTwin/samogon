"""CPU WARP, actual ChanceScale FAST tables and FP16 textures; no hardware adapter."""
import argparse
import ctypes as C
import math
import struct
import sys
from pathlib import Path
from ctypes import c_void_p as P, c_uint as U, c_int as I, byref

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from verify_chanceframe import Warp, Sub, vcall, check, compile_hlsl


class Fast(Warp):
    def buffer(self, data, structured=False):
        desc = (U * 6)(len(data), 0, 8 if structured else 4, 0,
                       0x40 if structured else 0, 4 if structured else 0)
        sub = Sub(C.cast(C.c_char_p(data), P), 0, 0)
        return self.create(3, (P, desc), (P, byref(sub)))

    def setup_fast(self, source, model):
        source = "#define CSFR main\n" + source
        print("CSFR cs_5_1 bytes", len(compile_hlsl(source, b"cs_5_1")))
        shader = compile_hlsl(source)
        self.cs = self.create(18, (P, shader), (C.c_size_t, len(shader)), (P, None))
        data = model.read_bytes()
        assert data[:4] == b"CSFR"
        angles, strengths, coherences, self.ns, self.nc, lut = struct.unpack_from("<6I", data, 16)
        self.params = struct.pack("<4I", angles, strengths, coherences, lut) + data[40:72]
        words, floats = struct.unpack_from("<II", data, 80)
        start = 88
        end = start + words * 4
        assert words == 2304 and floats == 1562500
        self.tab = self.buffer(data[start:end])
        lut = self.buffer(data[end:end + 4 * floats], True)
        self.lut = self.create(7, (P, lut), (P, None))

    def tex(self, w, h, data=None, staging=False):
        usage, bind, cpu = (3, 0, 0x20000) if staging else (0, 8 if data else 128, 0)
        desc = (U * 11)(w, h, 1, 1, 10, 1, 0, usage, bind, cpu, 0)
        sub = Sub(C.cast(C.c_char_p(data), P), w * 8, 0) if data else None
        return self.create(5, (P, desc), (P, byref(sub) if data else None))

    def apply(self, mode, colors, size):
        wi, hi, wo, ho = size
        base = len(self.refs)
        args = (struct.pack("<4I", wo, ho, wi, hi) + self.params
                + struct.pack("<2I4f2I", self.ns, self.nc, 255., 1/255, wo/wi, ho/hi, mode, 0))
        assert len(args) == 96
        cb = self.buffer(args)
        raw = b"".join(struct.pack("<4e", *rgb, 1) for rgb in colors)
        inp = self.tex(wi, hi, raw)
        srv = self.create(7, (P, inp), (P, None))
        dest = self.tex(wo, ho)
        uav = self.create(8, (P, dest), (P, None))
        self.call(69, (P, self.cs), (P, None), (U, 0))
        self.call(67, (U, 0), (U, 3), (P, (P * 3)(srv, None, self.lut)))
        self.call(71, (U, 0), (U, 2), (P, (P * 2)(cb, self.tab)))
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
        assert all(q[3] == 1 and all(math.isfinite(c) for c in q) for q in out)
        return out


def samples(size):
    w, h, _, _ = size
    for level in ((.01, .1, .2), (2, 4, 8), (16, 8, .25),
                  (32, 16, 8), (256, 128, 64), (1024, 64, 4), (65504, 4096, 32)):
        yield str(level), [level] * (w * h), level
    yield "SDR", [((x % 8) / 8, (y % 5) / 4, ((x + y) % 4) / 4)
                  for y in range(h) for x in range(w)], None
    yield "HDR gradient", [(2 + x, 4 + y, 128 - x * 2)
                           for y in range(h) for x in range(w)], None
    yield "orange edge", [(48, 16, 2) if x + y > w else (.125, .0625, .25)
                          for y in range(h) for x in range(w)], None
    yield "point light", [(256, 64, 8) if x == 15 and y == 23 else (.25, .125, .0625)
                          for y in range(h) for x in range(w)], None


def bilinear(src, size, index):
    w, h, ow, oh = size
    x, y = (index % ow + .5) * w / ow - .5, (index // ow + .5) * h / oh - .5
    a, b = math.floor(x), math.floor(y)
    def pixel(i, j):
        return src[max(0, min(h - 1, j)) * w + max(0, min(w - 1, i))]
    taps = [(pixel(i, j), (1 - abs(x - i)) * (1 - abs(y - j)))
            for i in (a, a + 1) for j in (b, b + 1)]
    return tuple(sum(t[k] * weight for t, weight in taps) for k in range(3))


def test(warp, mode, strict, size=(40, 30, 60, 45)):
    print(size)
    for name, colors, constant in samples(size):
        result = warp.apply(mode, colors, size)
        if constant:
            mean = [sum(px[k] for px in result) / len(result) for k in range(3)]
            err = max(abs(px[k]-constant[k]) / max(1, constant[k])
                      for px in result for k in range(3))
            print(name, "mean", [round(c, 4) for c in mean], "worst error", round(err, 5))
            if strict:
                assert err < .01
        elif name == "SDR":
            reference = warp.apply(1, colors, size)
            diff = max(abs(a - b) for p, q in zip(result, reference) for a, b in zip(p, q))
            print(name, "max change vs mode 1", diff)
            if strict:
                assert diff == 0
        else:
            ref = [bilinear(colors, size, i) for i in range(len(result))]
            peak = [max(p[k] for p in result) for k in range(3)]
            err = max(abs(p[k]-q[k]) for p, q in zip(result, ref) for k in range(3))
            print(name, "peak", peak, "max abs error vs linear", round(err, 4))
            if strict:
                assert err < (.1 if name == "HDR gradient" else 1.15)


if __name__ == "__main__":
    cli = argparse.ArgumentParser()
    cli.add_argument("--model", type=Path, required=True)
    cli.add_argument("--source", type=Path, default=HERE.parents[2] / "shaders" / "chancescale" / "chancescale_fast_ratio.hlsl")
    cli.add_argument("--mode", type=int, default=2)
    cli.add_argument("--extra", action="store_true")
    cli.add_argument("--strict", action="store_true")
    args = cli.parse_args()
    device = Fast()
    try:
        shader = args.source.read_text(encoding="utf-8-sig")
        # A standalone project shader lacks the prefix that the Rust desktop pipeline adds.
        if "#ifdef SAMOGON_HDR_FAST" in shader and "#define SAMOGON_HDR_FAST" not in shader:
            shader = "#define SAMOGON_HDR_FAST 1\n" + shader
        device.setup_fast(shader, args.model)
        test(device, args.mode, args.strict)
        if args.extra:
            for size in [(40, 30, 48, 36), (40, 30, 80, 60), (40, 30, 57, 55)]:
                test(device, args.mode, args.strict, size)
    finally:
        device.close()
