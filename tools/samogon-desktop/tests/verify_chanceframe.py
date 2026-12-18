"""D3D11 CPU-only WARP smoke test. Uses the ctypes D3D11 layout from
tools/chancescale/test_d3d11_ratio.py. Never requests a hardware adapter.
Usage: python -B verify_chanceframe.py [--shader PASS_FILE] [--prefix MVFG_FILE]
"""
import argparse
import ctypes as C
import math
import re
import struct
from pathlib import Path
from ctypes import c_void_p as P, c_uint as U, c_int as I, byref

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
W = H = 64
FLOAT4 = C.c_float * 4
PLANE = FLOAT4 * (W * H)
SHOW_B, MV_FLIP = 4, 256


class Sub(C.Structure):
    _fields_ = [("data", P), ("pitch", U), ("slice", U)]


def vcall(obj, slot, result, *args):
    vtable = C.cast(obj, C.POINTER(C.POINTER(P))).contents
    return C.WINFUNCTYPE(result, P, *[ty for ty, _ in args])(vtable[slot])(
        obj, *[value for _, value in args])


def check(hr, label):
    if hr < 0:
        raise RuntimeError(f"{label} failed, HRESULT 0x{hr & 0xffffffff:08x}")


def compile_hlsl(src, target=b"cs_5_0"):
    code = src.encode("utf-8")
    obj, err = P(), P()
    compile_fn = C.WinDLL("d3dcompiler_47.dll").D3DCompile
    compile_fn.argtypes = [P, C.c_size_t, P, P, P, P, P, U, U, P, P]
    hr = compile_fn(code, len(code), b"chanceframe.hlsl", None, None,
                    b"main", target, 1 << 15, 0, byref(obj), byref(err))
    if err:
        print(C.string_at(vcall(err, 3, P)).decode("utf8", "replace").strip())
        vcall(err, 2, U)
    check(hr, "D3DCompile")
    output = C.string_at(vcall(obj, 3, P), vcall(obj, 4, C.c_size_t))
    vcall(obj, 2, U)
    return output


class Warp:
    def __init__(self):
        self.dev, self.ctx, self.fl = P(), P(), U()
        levels = (U * 2)(0xb100, 0xb000)
        # D3D_DRIVER_TYPE_WARP = 5, no fallback to HARDWARE.
        hr = C.WinDLL("d3d11.dll").D3D11CreateDevice(
            None, 5, None, 0, levels, 2, 7, byref(self.dev), byref(self.fl), byref(self.ctx))
        check(hr, "D3D11CreateDevice WARP")
        print(f"WARP CPU only, feature level 0x{self.fl.value:x}")
        self.refs = [self.dev, self.ctx]

    def create(self, slot, *args):
        out = P()
        check(vcall(self.dev, slot, I, *args, (P, byref(out))), f"device slot {slot}")
        self.refs.append(out)
        return out

    def call(self, slot, *args):
        vcall(self.ctx, slot, None, *args)

    def texture(self, data=None, staging=False):
        # DXGI_FORMAT_R32G32B32A32_FLOAT
        usage, bind, cpu = (3, 0, 0x20000) if staging else (0, 8 if data is not None else 128, 0)
        desc = (U * 11)(W, H, 1, 1, 2, 1, 0, usage, bind, cpu, 0)
        sub = Sub(C.addressof(data), W * 16, 0) if data is not None else None
        return self.create(5, (P, desc), (P, byref(sub) if sub else None))

    def read(self, texture):
        staging = self.texture(staging=True)
        self.call(47, (P, staging), (P, texture))
        mapped = Sub()
        check(vcall(self.ctx, 14, I, (P, staging), (U, 0), (U, 1), (U, 0),
                    (P, byref(mapped))), "Map")
        out = PLANE()
        for row in range(H):
            C.memmove(C.addressof(out) + row * W * 16, mapped.data + row * mapped.pitch, W * 16)
        self.call(15, (P, staging), (U, 0))
        return out

    def setup(self, source, slot):
        groups = re.search(r"numthreads\s*\(\s*(\d+)\s*,\s*(\d+)\s*,\s*1\s*\)", source.rsplit("#endif", 1)[-1])
        self.tx, self.ty = map(int, groups.groups())
        assert self.tx == self.ty == 8
        print("Engine cs_5_1 bytecode length", len(compile_hlsl(source, b"cs_5_1")))
        self.slot = slot
        if slot == 0:
            source = source.replace("register(u9)", "register(u0)")
        blob = compile_hlsl(source)
        print(f"cs_5_0 compiled, outImg=u{slot}, cfSecond=u2, threads={self.tx}x{self.ty}")
        self.cs = self.create(18, (P, blob), (C.c_size_t, len(blob)), (P, None))
        # MIN_MAG_MIP_LINEAR, CLAMP on each axis, one texture level.
        desc = struct.pack("<4If2I6f", 0x15, 3, 3, 3, 0, 1, 1, 0, 0, 0, 0, 0, 1)
        self.sampler = self.create(23, (P, desc))

    def run(self, inputs, count, flags, render=64):
        begin = len(self.refs)
        args = struct.pack("<6I5fIIffI", render, render, render, render, W, H, 1, 1, 1, 1,
                           .5, count, flags, .1, 1000, 0)
        desc = (U * 6)(len(args), 0, 4, 0, 0, 0)
        init = Sub(C.cast(C.c_char_p(args), P), 0, 0)
        cb = self.create(3, (P, desc), (P, byref(init)))
        srvs = [self.create(7, (P, self.texture(plane)), (P, None)) for plane in inputs]
        outputs = [self.texture() for _ in range(count)]
        uavs = [self.create(8, (P, tex), (P, None)) for tex in outputs]
        if count == 1:
            uavs.append(P())
        self.call(69, (P, self.cs), (P, None), (U, 0))
        for index, values in ((67, srvs), (70, [self.sampler]), (71, [cb])):
            self.call(index, (U, 0), (U, len(values)), (P, (P * len(values))(*values)))
        for index, view in zip((self.slot, 2), uavs):
            self.call(68, (U, index), (U, 1), (P, byref(view)), (P, None))
        self.call(41, (U, (W + self.tx - 1) // self.tx), (U, (H + self.ty - 1) // self.ty), (U, 1))
        for index in (self.slot, 2):
            self.call(68, (U, index), (U, 1), (P, byref(P())), (P, None))
        images = [self.read(t) for t in outputs[:count]]
        for ref in reversed(self.refs[begin:]):
            vcall(ref, 2, U)
        del self.refs[begin:]
        return images

    def close(self):
        for ref in reversed(self.refs):
            vcall(ref, 2, U)


def scene(moving, flip=False, whole=False, render=64, inverted=False):
    a, b, zb, mb, za, ma = [PLANE() for _ in range(6)]
    for i in range(W * H):
        x, y = i % W, i // W
        for color, depth, motion, offset in ((a, za, ma, 0), (b, zb, mb, 6)):
            left, right = (16, 36) if W == 64 else (12, 30)
            inside = moving and left + offset <= x < right + offset and 12 <= y < 30
            color[i] = FLOAT4(1, .2, .1, 1) if inside else FLOAT4(.02, y / H, x / W, 1)
            rx, ry = (x + .5) * W / render, (y + .5) * H / render
            fg = moving and left + offset <= rx < right + offset and 12 <= ry < 30
            z = .15 if fg else .9
            depth[i] = FLOAT4(1 - z if inverted else z, 0, 0, 0)
            dx = (6 if flip else -6) * render / W
            motion[i] = FLOAT4(dx if fg or whole else 0, 0, 0, 0)
    return a, b, zb, mb, za, ma


def center(frame):
    weights = [max(0, p[0] - .02) for p in frame]
    return sum((i % W) * w for i, w in enumerate(weights)) / sum(weights)


def verify(warp, render):
    print(f"motion/depth {render}x{render}, output {W}x{H}")
    failures = []
    # Flat, low-contrast HDR change at zero motion: check time and alpha
    # independently of object tracking. Values span outside [0,1].
    inputs = scene(False, render=render)
    for i in range(W * H):
        inputs[0][i] = FLOAT4(-.1, 1.1, .2, .5)
        inputs[1][i] = FLOAT4(-.04, 1.16, .26, .75)
    for n in (1, 2):
        for j, frame in enumerate(warp.run(inputs, n, 2, render)):
            delta = .06 * (j + 1) / (n + 1)
            expected = (-.1 + delta, 1.1 + delta, .2 + delta, .75)
            assert max(abs(p[k] - expected[k]) for p in frame for k in range(4)) < .0001
        print(f"zero-motion HDR n={n}: phase and alpha OK")
    for label, flags in (("static", 0), ("show_b", SHOW_B), ("pan", 0), ("motion", 0),
                         ("flip", MV_FLIP), ("inverted", 1)):
        inputs = scene(label != "static", flags == MV_FLIP, label == "pan", render, flags == 1)
        for n in (1, 2):
            frames = warp.run(inputs, n, flags, render)
            assert all(math.isfinite(x) for f in frames for p in f for x in p)
            if label in ("static", "show_b"):
                error = max(abs(x - y) for f in frames for p, q in zip(f, inputs[1]) for x, y in zip(p, q))
                print(f"{label} n={n}: max error {error:.6f}")
                assert error < .0001
            else:
                centers = [center(frame) for frame in frames]
                first, last = map(center, inputs[:2])
                expected = [first + (last - first) * (j + 1) / (n + 1) for j in range(n)]
                widths = [sum(frame[20*W+x][0] > .5 for x in range(W)) for frame in frames]
                width = sum(inputs[0][20*W+x][0] > .5 for x in range(W))
                print(f"{label} n={n}: centers {[round(x,3) for x in centers]}, "
                      f"expected {[round(x,3) for x in expected]}, widths {widths} vs {width}")
                assert all(a < b for a, b in zip([first] + centers, centers + [last]))
                if max(abs(a - b) for a, b in zip(centers, expected)) >= 1.0 or any(abs(w-width)>1 for w in widths):
                    failures.append((label, n))
    assert not failures, f"shape/position mismatch {failures}"
    verify_edges(warp, render)
    print("PASS")


def verify_edges(warp, render):
    """12 px of travel gives integral ground truth at 1/2, 1/3 and 2/3.

    Check both edges even for isolated fragments that barely affect the centre.
    Red is a coverage marker. All motion and depth inputs use render coordinates.
    """
    failures, reference = [], {}
    scale = W / render
    for case in ("steady", "start", "turn", "opposite", "zero", "reverse", "dilate",
                 "exit", "post", "misalign", "diagonal", "trail"):
        mirror = case in ("misalign", "exit", "trail")
        flags = MV_FLIP if case == "opposite" else 0
        left = {"exit": W - 24, "misalign": 10}.get(case, 9)
        camera = -4 if case == "opposite" else 0
        post = case == "post"
        diagonal = case == "diagonal"
        a, b, zb, mb, za, ma = [PLANE() for _ in range(6)]

        def surface(i, step, offset):
            x, y = (i % W + .5) * step, (i // W + .5) * step
            x = W - x if mirror else x
            covered = post and 30 <= x < 33
            top = 9 + offset if diagonal else 12
            obj = not covered and left + offset <= x < left + offset + 18 and top <= y < top + 18
            return x, y, covered, obj

        for color, depth, motion, offset in ((a, za, ma, 0), (b, zb, mb, 12)):
            hi = left + offset + 18
            for i in range(W * H):
                x, y, covered, obj = surface(i, 1, offset)
                color[i] = FLOAT4(1, .2, .1, 1) if obj else (
                    FLOAT4(0, .9, .1, 1) if covered else FLOAT4(0, y / H, (x - (camera if offset else 0)) / W, 1))
                if i % W >= render or i // W >= render:
                    continue
                x, y, covered, obj = surface(i, scale, offset)
                depth[i] = FLOAT4(.1 if covered else .55 if obj else .98, 0, 0, 0)
                # A stores A -> previous, which can be stationary or reversed.
                speed = 12 if obj else camera
                if obj and not offset:
                    speed = {"start": 0, "turn": -12}.get(case, speed)
                if obj and offset and x >= hi - 2 * scale:
                    speed = {"zero": 0, "reverse": -12}.get(case, speed)
                if obj and offset and case == "trail" and x < left + offset + 2 * scale:
                    speed = 6
                if offset and case == "dilate" and hi <= x < hi + 2 * scale and 12 <= y < 30:
                    speed = 12
                dx = speed / scale * (1 if mirror else -1)
                motion[i] = FLOAT4(-dx if flags else dx, dx if diagonal else 0, 0, 0)

        for count in (1, 2):
            for j, frame in enumerate(warp.run((a, b, zb, mb, za, ma), count, flags, render), 1):
                # Identical A/B inputs apart from A's irrelevant previous-frame motion.
                if case == "steady":
                    reference[count, j] = bytes(frame)
                if case in ("start", "turn") and bytes(frame) != reference[count, j]:
                    failures.append(f"mA affected {case} {j}/{count+1}")
                lo = left + 12 * j // (count + 1)
                hi = lo + 18
                top = lo if diagonal else 12
                ahead = behind = extra = missing = 0
                for i, p in enumerate(frame):
                    assert all(math.isfinite(x) for x in p)
                    x = W - 1 - i % W if mirror else i % W
                    y = i // W
                    visible = lo <= x < hi and top <= y < top + 18 and not (post and 30 <= x < 33)
                    if visible:
                        missing += p[0] < .75
                    elif p[0] > .1:
                        extra += 1
                        ahead = max(ahead, (max(x, y) if diagonal else x) - hi + 1)
                        behind = max(behind, lo - (min(x, y) if diagonal else x))
                label = f"{case} {j}/{count+1}"
                print(f"{label}: ahead={ahead} behind={behind} extra={extra} missing={missing}")
                if extra or missing:
                    failures.append(label)
    assert not failures, f"contour errors {failures}"


def main():
    global W, H, PLANE
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "crates/larp-gpu/src/mvfg.hlsl")
    parser.add_argument("--shader", type=Path, default=ROOT / "crates/larp-gpu/src/chanceframe_pass.hlsl")
    parser.add_argument("--u0", action="store_true", help="Use u0 on 8-UAV drivers")
    parser.add_argument("--scaled", action="store_true", help="32x32 vectors and depth, 48x48 output")
    args = parser.parse_args()
    if args.scaled:
        W = H = 48
        PLANE = FLOAT4 * (W * H)
    head = args.prefix.read_text(encoding="utf-8-sig")
    if "#ifdef CHANCEFRAME" in head:
        head = "#define CHANCEFRAME 1\n" + head
    else:
        head = head.split("#if PASS == 1", 1)[0]
        head = re.sub(r"^RW.*register\(u[012]\);.*$", "", head, flags=re.M)
        head += "\nRWTexture2D<float4> cfSecond : register(u2);\n"
    code = head + "\n" + args.shader.read_text(encoding="utf-8-sig")
    warp = Warp()
    try:
        warp.setup(code, 0 if args.u0 or warp.fl.value < 0xb100 else 9)
        verify(warp, 32 if args.scaled else W)
        # A partial final workgroup still has to participate in group barriers.
        W = H = 63
        PLANE = FLOAT4 * (W * H)
        render = 42 if args.scaled else W
        inputs = scene(True, render=render)
        for count in (1, 2):
            for frame in warp.run(inputs, count, SHOW_B, render):
                assert bytes(frame) == bytes(inputs[1])
        verify_edges(warp, render)
        print(f"PASS partial groups {render} -> {W}")
    finally:
        warp.close()


if __name__ == "__main__":
    main()
