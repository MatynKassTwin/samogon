"""D3D11 CPU WARP check of the SDR stripe filter. No image files are read or written.

Run python -B verify_stripes.py [--shader PATH] [--probe "RRGGBB RRGGBB ..."].
Optional probe values are supplied in memory only. Use verify_chanceframe.py
from the same directory for the D3D11 device and staging texture helpers.
"""
import argparse
import ctypes as C
import math
from pathlib import Path
from statistics import mean

from verify_chanceframe import Warp, W, H, PLANE, FLOAT4, compile_hlsl

HERE = Path(__file__).resolve().parent
DEFAULT_SHADER = HERE / "stripe_filter.hlsl"
if not DEFAULT_SHADER.is_file():
    DEFAULT_SHADER = next(
        (p / "crates/larp-gpu/src/stripe_filter.hlsl" for p in HERE.parents
         if (p / "crates/larp-gpu/src/stripe_filter.hlsl").is_file()),
        DEFAULT_SHADER,
    )

WRAPPER = """
Texture2D<float4> src : register(t0);
RWTexture2D<float4> dst : register(u0);
[numthreads(8, 8, 1)]
void main(uint3 id : SV_DispatchThreadID)
{
    uint width, height;
    src.GetDimensions(width, height);
    if (id.x >= width || id.y >= height) return;
    int x = int(id.x), y = int(id.y), last = int(width) - 1;
    float4 center = src.Load(int3(x, y, 0));
    float3 l2 = src.Load(int3(max(x - 2, 0), y, 0)).rgb;
    float3 l1 = src.Load(int3(max(x - 1, 0), y, 0)).rgb;
    float3 r1 = src.Load(int3(min(x + 1, last), y, 0)).rgb;
    float3 r2 = src.Load(int3(min(x + 2, last), y, 0)).rgb;
    float3 l3 = src.Load(int3(max(x - 3, 0), y, 0)).rgb;
    float3 l4 = src.Load(int3(max(x - 4, 0), y, 0)).rgb;
    float3 r3 = src.Load(int3(min(x + 3, last), y, 0)).rgb;
    float3 r4 = src.Load(int3(min(x + 4, last), y, 0)).rgb;
    if (stripeChroma(center.rgb) <= 0.055) {
        dst[id.xy] = center;
        return;
    }
    dst[id.xy] = float4(reduceStripes(center.rgb, l4, l3, l2, l1, r1, r2, r3, r4), center.a);
}
"""


def dispatch(source, plane):
    p, u = C.c_void_p, C.c_uint
    shader = compile_hlsl(source, b"cs_5_0")
    print(f"D3DCompile cs_5_0: {len(shader)} bytes")
    dev = Warp()
    try:
        cs = dev.create(18, (p, shader), (C.c_size_t, len(shader)), (p, None))
        srv = dev.create(7, (p, dev.texture(plane)), (p, None))
        output = dev.texture()
        uav = dev.create(8, (p, output), (p, None))
        dev.call(69, (p, cs), (p, None), (u, 0))
        dev.call(67, (u, 0), (u, 1), (p, C.byref(srv)))
        dev.call(68, (u, 0), (u, 1), (p, C.byref(uav)), (p, None))
        dev.call(41, (u, (W + 7) // 8), (u, (H + 7) // 8), (u, 1))
        dev.call(68, (u, 0), (u, 1), (p, C.byref(p())), (p, None))
        return dev.read(output)
    finally:
        dev.close()


def err(a, b):
    return max(abs(v - w) for v, w in zip(a, b))


def excess(rgb):
    return max(0.0, min(rgb[0], rgb[2]) - rgb[1])


def stats(label, row):
    chroma = [excess(c) for c in row]
    avg_step = mean(abs(a - b) for a, b in zip(chroma, chroma[1:]))
    print(f"{label} (0..255): mean magenta excess={mean(chroma):.3f}, "
          f"peak={max(chroma):.3f}, mean absolute adjacent change={avg_step:.3f}")


def verify(shader, probe):
    controls = {
        "black": (0, 0, 0), "gray": (127, 127, 127), "white": (255, 255, 255),
        "red": (255, 0, 0), "green": (0, 255, 0), "blue": (0, 0, 255),
        "orange": (255, 129, 86), "magenta": (255, 0, 255), "purple": (150, 45, 136),
    }
    clean = {name: [rgb] * W for name, rgb in controls.items()}
    clean["ramp"] = [(4*x, 4*x, 4*x) for x in range(W)]
    clean["smooth magenta ramp"] = [(4*x, 0, 4*x) for x in range(W)]
    # A monotone transition into a highlight is not a stripe shoulder.
    ramp = [(v, 0, v) for v in (min(255, max(0, (x - 24) * 32)) for x in range(W))]
    clean["steep magenta ramp"] = ramp
    clean["steep magenta fall"] = ramp[::-1]
    clean["soft highlight edge"] = [controls["gray"]] * 22 + [(159, 90, 160)] * 2 + [controls["magenta"]] * (W - 24)
    clean["color bars"] = [list(controls.values())[x // 8] for x in range(W)]
    clean["magenta edge"] = [controls["magenta" if x < W // 2 else "gray"] for x in range(W)]
    clean["alternating orange"] = [controls["orange" if x % 2 else "gray"] for x in range(W)]
    clean["border"] = [controls["purple" if x in (0, W-1) else "gray"] for x in range(W)]
    clean["broad purple"] = [controls["purple" if 16 <= x < 42 else "gray"] for x in range(W)]
    clean["gray to purple"] = [(180, 160 - 2*x, 180) for x in range(W)]
    stripes = {}
    for bg in ("gray", "orange", "blue"):
        for width in (1, 2):
            mask = [3 <= x < W - 3 and (x - 3) % (2 * width) < width for x in range(W)]
            reference = controls[bg]
            row = [(220, 15, 210) if active else reference for active in mask]
            stripes[f"{width}px on {bg}"] = row, mask, reference
    # A bilinear stretch may turn narrow alternating stripes into rounded
    # peaks and contaminate even the local minima. Test arbitrary phases.
    bands = []
    for period in (5, 6, 7):
        for phase in (0.0, 0.21, 0.65):
            colors = []
            for x in range(W):
                signal = math.sin(2 * math.pi * (x / period + phase))
                delta = round(53 + 28 * signal)
                colors.append((38 + delta, 38, 38 + delta))
            bands.append(colors)
    rows = list(clean.values()) + [v[0] for v in stripes.values()] + bands
    if probe:
        if not 5 <= len(probe) <= W:
            raise ValueError(f"--probe must contain 5..{W} colors")
        # Match the wrapper's clamp at the end of the optional short row.
        rows.append(probe + [probe[-1]] * (W - len(probe)))
    assert len(rows) <= H
    src = PLANE()
    for y, row in enumerate(rows):
        for x, rgb in enumerate(row):
            src[y * W + x] = FLOAT4(*(v / 255 for v in rgb), (x + 1) / W)
    result = dispatch(shader.read_text(encoding="utf-8-sig") + "\n" + WRAPPER, src)
    assert all(math.isfinite(v) and -1e-6 <= v <= 1.000001 for px in result for v in px)
    assert all(a[3] == b[3] for a, b in zip(src, result)), "alpha changed"
    outputs = [[tuple(255 * v for v in result[y*W+x][:3]) for x in range(W)]
               for y in range(len(rows))]
    for y, (name, row) in enumerate(clean.items()):
        peak = max(err(a, b) for a, b in zip(row, outputs[y]))
        print(f"control {name}: max RGB error={peak:.6f}/255")
        assert peak < 0.001, name
    for y, (name, (row, active, target)) in enumerate(stripes.items(), start=len(clean)):
        def mae(pixels):
            return mean(abs(c - ref) for px, hit in zip(pixels, active) if hit
                        for c, ref in zip(px, target))
        before, after = mae(row), mae(outputs[y])
        bleed = max(err(px, target) for px, hit in zip(outputs[y], active) if not hit)
        print(f"{name}: damaged RGB MAE {before:.3f} -> {after:.3f}/255, "
              f"max clean-neighbor change={bleed:.6f}/255")
        assert after < 0.1 * before and bleed < .001, name
    for y, row in enumerate(bands, start=len(clean) + len(stripes)):
        after = outputs[y][4:-4]
        before = mean(excess(px) for px in row[4:-4])
        residual = mean(excess(px) for px in after)
        assert residual < .2 * before, (y, before, residual)
        assert all(35 <= px[1] < 68 for px in after), "avoid black replacement"
    print(f"PASS {len(bands)} variable-width, tinted valleys")
    if probe:
        filtered = outputs[-1][:len(probe)]
        print(f"Probe n={len(probe)}, changed by >0.5/255: "
              f"{sum(err(a,b) > .5 for a,b in zip(probe, filtered))}")
        stats("before", probe)
        stats("after", filtered)
    print("PASS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--shader", type=Path, default=DEFAULT_SHADER)
    parser.add_argument("--probe", default="")
    args = parser.parse_args()
    colors = [tuple(bytes.fromhex(value)) for value in args.probe.split()]
    if any(len(rgb) != 3 for rgb in colors):
        parser.error("Use RRGGBB colors separated by spaces.")
    verify(args.shader, colors)


if __name__ == "__main__":
    main()
