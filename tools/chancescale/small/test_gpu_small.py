"""Small-variant version of ../test_gpu.py: patch 7/5/3 taps, optional low-resolution hash (entries CSBase,CSGradL,CSHashL,CSApply),
reference = variants.CS (numpy). Model: .npz saved by exp.py --save; --patch/--hash/--blur must match the model.

Original doc: Run the three ChanceScale HLSL passes on the GPU (Vulkan, through dxc -spirv and wgpu) and compare the
result with the numpy reference from ChanceLM.

    pip install wgpu numpy
    python tools/chancescale/test_gpu.py --chancelm <path to ChanceLM checkout>/src \
        --model <path>/chancescale_game.npz [--dxc <path to dxc.exe>]

The reference code and the model are not part of this repository (the ChanceLM repository is private).
"""

import argparse
import pathlib
import struct
import subprocess
import sys
import tempfile

import numpy as np
import wgpu

ROOT = pathlib.Path(__file__).resolve().parents[3]
SHADER = ROOT / "shaders" / "chancescale" / "chancescale_small.hlsl"


def compile_spirv(dxc: str, entry: str, out: pathlib.Path, shader: pathlib.Path = SHADER, defines: tuple = ()) -> bytes:
    cmd = [dxc, "-spirv", "-fspv-target-env=vulkan1.1", "-DCS_OUT_BUFFER", *[f"-D{d}" for d in defines], "-T", "cs_6_6", "-E", entry, str(shader), "-Fo", str(out)]
    subprocess.run(cmd, check=True, capture_output=True, text=True)
    return out.read_bytes()


def test_image(h: int, w: int) -> np.ndarray:
    """Synthetic picture 0..255 with edges, thin lines, gradients and a little noise."""
    rng = np.random.default_rng(7)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    img = np.zeros((h, w, 3))
    img[..., 0] = 90 + 60 * np.sin(xx / 9.0) + 30 * np.cos(yy / 7.0)
    img[..., 1] = 110 + 50 * np.sin((xx + yy) / 13.0)
    img[..., 2] = 80 + 70 * np.cos(xx / 21.0)
    img[h // 4 : h // 2, w // 5 : w // 2] = (220, 40, 40)
    img[h // 2 : 3 * h // 4, w // 2 : 4 * w // 5] = (30, 200, 230)
    r2 = (xx - w * 0.7) ** 2 + (yy - h * 0.3) ** 2
    img[r2 < (h * 0.18) ** 2] = (250, 250, 20)
    img[:, w // 3] = (255, 255, 255)  # one-pixel vertical line
    img[h // 8, :] = (10, 10, 10)  # one-pixel horizontal line
    img += rng.normal(0, 2.0, img.shape)
    return np.clip(img, 0, 255)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True, help="ChanceLM src folder (contains chancelm/)")
    ap.add_argument("--model", required=True)
    ap.add_argument("--dxc", default="dxc")
    ap.add_argument("--h", type=int, default=90)
    ap.add_argument("--w", type=int, default=160)
    ap.add_argument("--patch", type=int, default=7)
    ap.add_argument("--hash", default="out")
    ap.add_argument("--blur", type=int, default=5)
    ap.add_argument("--nolut", action="store_true")
    ap.add_argument("--input", help="low-res picture as .npy float (h, w, 3), 0..255; replaces the synthetic one")
    ap.add_argument("--save", help="write the GPU result to this .npy file")
    ap.add_argument("--shader", default=str(SHADER), help="HLSL file to test")
    ap.add_argument("--entries", default="CSBase,CSGrad,CSApply", help="entry points, run in this order (one per pass)")
    ap.add_argument("--define", action="append", default=[], help="extra dxc -D define, repeatable")
    ap.add_argument("--bench", type=int, default=0, help="frames to time after the check (0 = skip)")
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
    from variants import CS

    m = CS.load(a.model)
    m.hash_mode, m.blur_n = a.hash, a.blur
    if a.nolut:
        m.lut = None
    low = a.hash == "low"
    if a.entries == "CSBase,CSGrad,CSApply" and low:
        a.entries = "CSBase,CSGradL,CSHashL,CSApply"
    a.define = list(a.define) + [f"P_TAPS={m.p}", f"BLUR_N={a.blur}"] + (["LOWHASH"] if low else [])
    assert m.s == 2 and m.p == a.patch and len(m.str_edges) <= 4 and len(m.coh_edges) <= 4
    lr = np.load(a.input).astype(np.float64) if a.input else test_image(a.h, a.w)
    h, w = lr.shape[:2]
    H, W = 2 * h, 2 * w
    ref = m.upscale(lr)
    # CS.load returns ChanceScale; CS.upscale/_key come from the subclass

    adapter = wgpu.gpu.request_adapter_sync(power_preference="high-performance")
    has_ts = "timestamp-query" in adapter.features
    dev = adapter.request_device_sync(required_features=["timestamp-query"] if has_ts else [])
    print("GPU:", dev.adapter.info["device"])
    tmp = pathlib.Path(tempfile.mkdtemp())
    names = tuple(a.entries.split(","))
    mods = {e: dev.create_shader_module(code=compile_spirv(a.dxc, e, tmp / f"{e}.spv", pathlib.Path(a.shader), tuple(a.define))) for e in names}

    se = list(m.str_edges) + [0.0] * (4 - len(m.str_edges))
    ce = list(m.coh_edges) + [0.0] * (4 - len(m.coh_edges))
    params = struct.pack("<8I4f4f2I2f", W, H, w, h, m.na, m.ns, m.nc, int(m.lut is not None),
                         *se, *ce, len(m.str_edges), len(m.coh_edges), 255.0, 1.0 / 255.0)
    U, S = wgpu.BufferUsage, wgpu.ShaderStage
    pbuf = dev.create_buffer_with_data(data=params, usage=U.UNIFORM)
    filt = dev.create_buffer_with_data(data=m.filters.astype(np.float32).tobytes(), usage=U.STORAGE)
    lut = m.lut if m.lut is not None else np.zeros(4, np.float32)
    lbuf = dev.create_buffer_with_data(data=np.asarray(lut, np.float32).tobytes(), usage=U.STORAGE)
    ycc = dev.create_buffer(size=H * W * 3 * 4, usage=U.STORAGE)
    jj = dev.create_buffer(size=H * W * 3 * 4, usage=U.STORAGE)

    T = wgpu.TextureUsage
    tin = dev.create_texture(size=(w, h, 1), format="rgba32float", usage=T.TEXTURE_BINDING | T.COPY_DST)
    rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
    dev.queue.write_texture({"texture": tin}, rgba.tobytes(), {"bytes_per_row": w * 16, "rows_per_image": h}, (w, h, 1))
    bkt = dev.create_buffer(size=max(h * w, 1) * 4, usage=U.STORAGE)
    obuf = dev.create_buffer(size=W * H * 16, usage=U.STORAGE | U.COPY_SRC)

    ent = lambda b, **k: {"binding": b, "visibility": S.COMPUTE, **k}  # noqa: E731
    layout = dev.create_bind_group_layout(entries=[
        ent(0, buffer={"type": "uniform"}),
        ent(1, texture={"sample_type": "unfilterable-float", "view_dimension": "2d"}),
        ent(2, buffer={"type": "storage"}),
        ent(3, buffer={"type": "storage"}),
        ent(4, buffer={"type": "read-only-storage"}),
        ent(5, buffer={"type": "read-only-storage"}),
        ent(6, buffer={"type": "storage"}),
        ent(7, buffer={"type": "storage"}),
    ])
    bg = dev.create_bind_group(layout=layout, entries=[
        {"binding": 0, "resource": {"buffer": pbuf, "offset": 0, "size": len(params)}},
        {"binding": 1, "resource": tin.create_view()},
        {"binding": 2, "resource": {"buffer": ycc, "offset": 0, "size": ycc.size}},
        {"binding": 3, "resource": {"buffer": jj, "offset": 0, "size": jj.size}},
        {"binding": 4, "resource": {"buffer": filt, "offset": 0, "size": filt.size}},
        {"binding": 5, "resource": {"buffer": lbuf, "offset": 0, "size": lbuf.size}},
        {"binding": 6, "resource": {"buffer": obuf, "offset": 0, "size": obuf.size}},
        {"binding": 7, "resource": {"buffer": bkt, "offset": 0, "size": bkt.size}},
    ])
    pl = dev.create_pipeline_layout(bind_group_layouts=[layout])
    pipes = {e: dev.create_compute_pipeline(layout=pl, compute={"module": mods[e], "entry_point": e}) for e in names}

    def record(enc, qs=None):
        for i, e in enumerate(names):
            ts = {"query_set": qs, "beginning_of_pass_write_index": 2 * i, "end_of_pass_write_index": 2 * i + 1} if qs else None
            cp = enc.begin_compute_pass(timestamp_writes=ts) if ts else enc.begin_compute_pass()
            cp.set_pipeline(pipes[e])
            cp.set_bind_group(0, bg)
            lowres = e.endswith("L") and e != "CSApply"
            cp.dispatch_workgroups(((w if lowres else W) + 15) // 16, ((h if lowres else H) + 15) // 16, 1)
            cp.end()

    enc = dev.create_command_encoder()
    record(enc)
    rb = dev.create_buffer(size=W * 16 * H, usage=U.COPY_DST | U.MAP_READ)
    enc.copy_buffer_to_buffer(obuf, 0, rb, 0, W * H * 16)
    dev.queue.submit([enc.finish()])
    rb.map_sync(wgpu.MapMode.READ)
    got = np.frombuffer(rb.read_mapped(), np.float32).reshape(H, W, 4)[..., :3] * 255.0

    if a.save:
        np.save(a.save, got)
    d = np.abs(got - ref)
    print(f"entries {names} defines {a.define}")
    print(f"size {w}x{h} -> {W}x{H}, LUT {'on' if m.lut is not None else 'off'}")
    print(f"mean abs diff {d.mean():.5f} /255, max {d.max():.3f}, pixels > 0.5: {100.0 * (d > 0.5).mean():.3f} %")
    ok = d.mean() < 0.05
    print("PASS" if ok else "FAIL")
    if a.bench:
        import time

        for _ in range(5):  # warm up
            e = dev.create_command_encoder(); record(e); dev.queue.submit([e.finish()])
        dev.queue.on_submitted_work_done_sync()
        t0 = time.perf_counter()
        for _ in range(a.bench):
            e = dev.create_command_encoder(); record(e); dev.queue.submit([e.finish()])
        dev.queue.on_submitted_work_done_sync()
        wall = (time.perf_counter() - t0) / a.bench * 1000
        print(f"bench {a.bench} frames, wall time per frame (3 passes): {wall:.3f} ms")
        if has_ts:
            qs = dev.create_query_set(type="timestamp", count=2 * len(names))
            res = dev.create_buffer(size=2 * len(names) * 8, usage=U.QUERY_RESOLVE | U.COPY_SRC)
            rd = dev.create_buffer(size=2 * len(names) * 8, usage=U.COPY_DST | U.MAP_READ)
            tot = np.zeros(len(names))
            n = max(5, min(a.bench, 30))
            for _ in range(n):
                e = dev.create_command_encoder(); record(e, qs)
                e.resolve_query_set(qs, 0, 2 * len(names), res, 0)
                e.copy_buffer_to_buffer(res, 0, rd, 0, 2 * len(names) * 8)
                dev.queue.submit([e.finish()])
                rd.map_sync(wgpu.MapMode.READ)
                t = np.frombuffer(rd.read_mapped(), np.uint64).astype(np.float64); rd.unmap()
                tot += (t[1::2] - t[0::2]) / 1e6
            period = dev.queue.get_timestamp_period() if hasattr(dev.queue, "get_timestamp_period") else 1.0
            tot = tot / n * period
            print("GPU time per pass (ms): " + ", ".join(f"{nm} {v:.3f}" for nm, v in zip(names, tot)) + f"; total {tot.sum():.3f}")
        else:
            print("timestamp queries not available: only wall time")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
