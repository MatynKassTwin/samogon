"""Exercise ChanceFrame's two real endpoints at non-integral motion/depth sizes.

Only the red channel labels coverage. The background moves separately.
Keep this WARP regression independent of game files, screenshots and clocks.
"""
from collections import Counter
import math
from pathlib import Path
import random

import verify_chanceframe as m


def test(driver, size, render, dx=12, dy=0, left=16, top=21, width=24, height=18,
         d=.56, da=.56, force="", camera=0):
    def inside(x, y, phase):
        x -= phase * dx
        y -= phase * dy
        return left <= x < left + width and top <= y < top + height

    m.W = m.H = size
    m.PLANE = m.FLOAT4 * (size * size)
    a, b, zb, mb, za, ma = [m.PLANE() for _ in range(6)]
    for color, depth, motion, phase in ((a, za, ma, 0), (b, zb, mb, 1)):
        for y in range(size):
            for x in range(size):
                i = y * size + x
                obj = inside(x + .5, y + .5, phase)
                color[i] = m.FLOAT4(1, .25, .1, .75) if obj else m.FLOAT4(0, (x - phase * camera) / size, .3, .75)
        step = size / render
        for y in range(render):
            for x in range(render):
                u, v = (x + .5) * step, (y + .5) * step
                i = y * size + x
                obj = inside(u, v, phase)
                depth[i] = m.FLOAT4((d if phase else da) if obj else .99, 0, 0, 0)
                vx, vy = (dx, dy) if obj else (camera, 0)
                if phase:
                    if force == "nan" and (x + y) % 11 == 0:
                        vx = float("nan")
                    if force == "noise" and obj and x % 3 == 0:
                        vx += .28
                    if force == "rim" and obj:
                        border = min(abs(left + dx - u), abs(left + dx + width - u),
                                     abs(top + dy - v), abs(top + dy + height - v))
                        if border < step:
                            vx = vy = 0
                motion[i] = m.FLOAT4(-vx / step, -vy / step, 0, 0)
    errors = Counter()
    for count in (1, 2):
        result = driver.run((a, b, zb, mb, za, ma), count, 0, render)
        for j, image in enumerate(result, 1):
            # All velocities are multiples of 6 so both temporal thirds
            # and the midpoint have an unambiguous pixel-centre truth.
            phase = j / (count + 1)
            for i, rgba in enumerate(image):
                x, y = i % size + .5, i // size + .5
                obj = inside(x, y, phase)
                assert abs(rgba[3] - .75) < 1e-5, (i, "alpha", rgba[3])
                if not all(map(math.isfinite, rgba)):
                    errors["corrupt"] += 1
                    continue
                errors["expected"] += int(obj)
                if rgba[0] > .25 and not obj:
                    errors["extra"] += 1
                if rgba[0] < .75 and obj:
                    errors["holes"] += 1
    return errors


CASES = (
    ("steady", {}),
    ("misaligned", dict(top=20, left=15)),
    ("diagonal", dict(dx=12, dy=12)),
    ("thin", dict(dx=18, width=5)),
    ("fast", dict(dx=30, left=7, width=12)),
    ("pan", dict(camera=-6)),
    ("depth", dict(da=.48, d=.58)),
    ("unreliable", dict(force="rim")),
    ("fast_pan", dict(dx=24, width=12, left=10, camera=-6)),
    ("noise", dict(force="noise")),
    ("reverse", dict(dx=-18, dy=-6, left=27, top=23)),
    ("missing", dict(force="nan")),
)


def sweep():
    rng = random.Random(3741)
    for _ in range(44):
        w = rng.choice([5, 12, 16, 24, 28, 30])
        h = rng.choice([4, 6, 12, 20, 24])
        dx = rng.choice([-24, -18, -12, -6, 6, 12, 18, 24])
        dy = rng.choice([-18, -12, -6, 0, 0, 0, 6, 12, 18])
        x = rng.randint(5 + max(0, -dx), 72 - w - 5 - max(0, dx))
        y = rng.randint(5 + max(0, -dy), 72 - h - 5 - max(0, dy))
        camera = rng.choice([6, -6, 0, 0])
        render = rng.choice([72, 48, 42, 36, 36, 36, 30, 30])
        yield render, dict(dx=dx, dy=dy, left=x, top=y, width=w, height=h, camera=camera)


def main():
    root = Path(__file__).resolve().parents[3] / "crates/larp-gpu/src"
    prefix = (root / "mvfg.hlsl").read_text(encoding="utf-8-sig")
    shader = (root / "chanceframe_pass.hlsl").read_text(encoding="utf-8-sig")
    driver = m.Warp()
    try:
        driver.setup("#define CHANCEFRAME 1\n" + prefix + "\n" + shader, 9 if driver.fl.value >= 0xb100 else 0)
        for render in (72, 48, 42, 36, 30):
            for name, params in CASES:
                e = test(driver, 72, render, **params)
                assert not e["corrupt"], (render, name, e)
                if name in ("missing", "unreliable", "noise"):
                    # Invalid/missing B vectors can hide part of a moving layer.
                    # Those holes must not turn into a second silhouette.
                    assert e["extra"] <= 4 and e["holes"] <= 54, (render, name, e)
                elif name == "fast":
                    assert e["extra"] <= 2 and not e["holes"], (render, name, e)
                else:
                    assert not e["extra"] and not e["holes"], (render, name, e)
        solid, thin = Counter(), Counter()
        for render, params in sweep():
            counts = test(driver, 72, render, **params)
            assert not counts["corrupt"]
            (thin if min(params["width"], params["height"]) <= 6 else solid).update(counts)
        assert not solid["extra"] and not solid["holes"], solid
        # A 4x5 output fragment at 42% can occupy fewer than 2x2 depth samples.
        # Track the misses too. Returning only background must not pass.
        assert thin["expected"] > 6000 and thin["extra"] <= 180 and thin["holes"] <= 350, thin
        print("PASS 104 motion pairs at 2x and 3x", dict(solid), dict(thin))
    finally:
        driver.close()


if __name__ == "__main__":
    main()
