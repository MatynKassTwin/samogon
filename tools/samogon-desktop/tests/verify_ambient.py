"""Compile the shipping ambient passes and exercise HDR edge cases with D3D11 WARP."""
import ctypes as C
import math
import struct
import sys
from ctypes import c_void_p as P, c_uint as U, c_int as I, byref
from pathlib import Path

from verify_chanceframe import Warp, Sub, vcall, check, compile_hlsl

ROOT = Path(__file__).resolve().parents[3]
ENTRIES = {
    "KEEP": ("keep", "mean"),
    "PLACE": ("place",),
    "GATHER": ("gather",),
    "RAISE": ("raise",),
    "REFLECT": ("cap_reflect",),
    "AIR": ("clear_air",),
}


def shader(src, entry, defs):
    part = next(p for p, names in ENTRIES.items() if entry in names)
    return "".join("#define " + flag + "\n" for flag in (part, entry + " main", *defs)) + src


class Probe(Warp):
    def buf(self, blob, stride=0):
        desc = (U * 6)(len(blob), 0, 128 if stride else 4, 0, 64 if stride else 0, stride)
        sub = Sub(C.cast(C.c_char_p(blob), P), 0, 0)
        return self.create(3, (P, desc), (P, byref(sub)))

    def tex(self, layers, data=None, fmt=2, staging=False, depth=False):
        usage, bind, cpu = (3, 0, 0x20000) if staging else (0, 8 if depth else 128, 0)
        if layers == 1:
            desc = (U * 11)(8, 8, 1, 1, fmt, 1, 0, usage, bind, cpu, 0)
        else:
            desc = (U * 9)(8, 8, layers, 1, fmt, usage, bind, cpu, 0)
        pitch = 8 * (16 if fmt == 2 else 4)
        sub = Sub(C.cast(C.c_char_p(data), P), pitch, pitch * 8) if data else None
        return self.create(5 if layers == 1 else 6, (P, desc), (P, byref(sub) if data else None))

    def apply(self, src, entry, defs, colors):
        base = len(self.refs)
        code = shader(src, entry, defs).replace("[RootSignature(RS)]", "")
        binary = compile_hlsl(code)
        compute = self.create(18, (P, binary), (C.c_size_t, len(binary)), (P, None))
        layers = 2 if entry == "clear_air" else 1
        fixed = "FIXED_FILL" in defs
        cb = self.buf(struct.pack("<6f2I8f", 0. if fixed else 1., .09 if fixed else 0.,
                                  1., .6, .1, .45, 8, 8, 1., 1.5, 1.5, 3., .5, .033, 0., 0.))
        # The fixed path must never depend on unfilled directional samples.
        cells = self.buf(struct.pack("<4f", .2, .2, .2, 1.) * 4609, 16)
        nan = float("nan")
        p = (nan,) * 4 if fixed else (0., 0., 0., .2)
        points = self.buf(struct.pack("<4f", *p) * (3 if fixed else 160 * 90 * 3), 16)
        fmt = 42 if entry == "raise" else 2
        if fmt == 42:
            # One packed magenta probe, one saturated white probe, one dark.
            raw = b"".join(struct.pack("<I", [0xfffc01ff, 0xffffffff, 0][i % 3]) for i in range(64))
        else:
            raw = b"".join(struct.pack("<4f", *colors[i % len(colors)]) for i in range(64 * layers))
        image = self.tex(layers, raw, fmt)
        depth = self.tex(1, struct.pack("<64f", *([.05, 0., nan, .07] * 16)), 41, depth=True)
        srv = self.create(7, (P, depth), (P, None))
        views = (P * 3)(*(self.create(8, (P, t), (P, None)) for t in (image, cells, points)))
        self.call(69, (P, compute), (P, None), (U, 0))
        self.call(67, (U, 0), (U, 1), (P, byref(srv)))
        self.call(71, (U, 0), (U, 1), (P, byref(cb)))
        self.call(68, (U, 0), (U, 3), (P, views), (P, None))
        self.call(41, (U, 1), (U, 1), (U, 1))
        self.call(68, (U, 0), (U, 3), (P, (P * 3)()), (P, None))
        stage = self.tex(layers, fmt=fmt, staging=True)
        self.call(47, (P, stage), (P, image))
        mapped = Sub()
        check(vcall(self.ctx, 14, I, (P, stage), (U, 0), (U, 1), (U, 0),
                    (P, byref(mapped))), "Map")
        out = []
        for z in range(layers):
            for j in range(8):
                row = C.string_at(mapped.data + z * mapped.slice + j * mapped.pitch, 8 * (4 if fmt == 42 else 16))
                out.extend(struct.iter_unpack("<I" if fmt == 42 else "<4f", row))
        self.call(15, (P, stage), (U, 0))
        for ref in reversed(self.refs[base:]):
            vcall(ref, 2, U)
        del self.refs[base:]
        return out


def check_guarded(source):
    defs = ("FIXED_FILL", "NO_AO", "SAMOGON_GUARDED")

    class EdgeProbe(Probe):
        def buf(self, blob, stride=0):
            if not stride and len(blob) == 64:
                blob = blob[:36] + struct.pack("<f", 4.) + blob[40:]
            return super().buf(blob, stride)

        def tex(self, layers, data=None, fmt=2, staging=False, depth=False):
            if fmt == 42 and data is not None and not staging:
                data = b"".join(struct.pack("<I", (14 << 27) | (256 << 18)
                                | ((363 + (i & 1)) << 9) | 256) for i in range(64))
            return super().tex(layers, data, fmt, staging, depth)

    d = EdgeProbe()
    try:
        black = [(0., 0., 0., 1.)]
        out = d.apply(source, "raise", defs, black)
        for i, (word,) in enumerate(out):
            rgb = [((word >> b) & 511) * 2.**((word >> 27) - 24) for b in (0, 9, 18)]
            expected = [.25, (363 + (i & 1))/1024, .25]
            assert max(abs(x-y) for x, y in zip(rgb, expected)) < .002, (i, rgb)
        keep = source.replace("RWTexture2D<float3> radiance", "RWTexture2D<float4> radiance")
        keep = keep.replace("float3 c = radiance[min(p, uint2(w, h) - 1)];",
                            "float3 c = 2*y+x < at.x ? float3(1024,0,1024) : float3(.125,.125,.125);")
        keep = keep.replace("cells[at.y * CX + at.x] = float4(avg, 1.0);",
                            "radiance[at.xy] = float4(avg, 1.0);")
        assert "2*y+x < at.x" in keep and "radiance[at.xy] =" in keep
        row = d.apply(keep, "keep", defs, black)
        for color in row[:2]:
            assert max(abs(x - .12413793) for x in color[:3]) < .0001, color
        assert row[2][0] > 20 and row[2][2] > 20, row[2]
        print("PASS guarded ambient colour boundary and isolated radiance spike")
    finally:
        d.close()


def run(source):
    src = source.read_text(encoding="utf-8").split('const SOURCE: &str = r#"', 1)[1].split('"#;', 1)[0]
    colors = [(float("nan"), 1., 1., .5), (10., 0., 9., .25), (1000., 1000., 1000., .75),
              (.13, .12, .09, .125), (.05, .06, .07, float("inf")), (-3., .01, .01, .375),
              (float("inf"), .5, .25, .75), (0., 0., 0., -1.)]
    device = Probe()
    compiled, checked = 0, 0
    try:
        for defs in [(), ("SMALL_GRID", "HALF_AO"), ("FIXED_FILL", "HALF_AO"),
                     ("FIXED_FILL", "NO_AO"), ("SMALL_GRID", "NO_AO"), ("FIXED_FILL",),
                     ("FIXED_FILL", "NO_AO", "SAMOGON_GUARDED"), ("FIXED_FILL", "HALF_AO", "SAMOGON_GUARDED"),
                     ("FIXED_FILL", "SAMOGON_GUARDED")]:
            for part, entries in ENTRIES.items():
                if "FIXED_FILL" in defs and part in ("GATHER", "PLACE"):
                    continue
                for entry in entries:
                    assert compile_hlsl(shader(src, entry, defs), b"cs_5_1")
                    compiled += 1
            for entry in ("clear_air", "cap_reflect", "raise"):
                out = device.apply(src, entry, defs, colors)
                for i, pixel in enumerate(out):
                    if entry == "raise":
                        bits = pixel[0]
                        rgb = [((bits >> shift) & 511) * 2.0 ** ((bits >> 27) - 24) for shift in (0, 9, 18)]
                        assert min(rgb) > .02 and max(rgb) < 1., (defs, entry, rgb)
                    else:
                        before = colors[i % len(colors)]
                        assert all(math.isfinite(c) for c in pixel), (defs, entry, pixel)
                        expected_alpha = before[3] if math.isfinite(before[3]) else 0.
                        assert pixel[3] == expected_alpha, (defs, entry, pixel, before)
                        assert min(pixel[:3]) >= 0. and max(pixel[:3]) < 1., (defs, entry, pixel)
                        if i % len(colors) == 3:
                            assert max(abs(a - b) for a, b in zip(pixel, before)) < 1e-5
                        if i % len(colors) == 1:
                            assert max(pixel[:3]) - min(pixel[:3]) < .02
                    checked += 1
    finally:
        device.close()
    print(f"PASS {compiled} ambient cs_5_1 builds and {checked} WARP pixel checks")
    check_guarded(src)


if __name__ == "__main__":
    run(Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "crates/larp-gpu/src/ambient_rdna1.rs")
