"""Compare ChanceScale coefficient-storage variants (shaders/chancescale/chancescale_coef.hlsl): accuracy against
the numpy reference, PSNR on three synthetic scene frames, and GPU time at 1280x720 output.

    python tools/chancescale/coef_bench.py --chancelm <ChanceLM>/src --model <...>/chancescale_game.npz \
        --dxc <dxc.exe> [--runs 3] [--variants name,name]

Variant = (defines, filter pack, lut pack, UseLut). Timings are medians of --runs benchmark runs.
"""

import argparse
import pathlib
import statistics
import struct
import subprocess
import sys
import tempfile

import numpy as np
import wgpu

sys.path.insert(0, str(pathlib.Path(__file__).parent))
from export_model import pack_filters, pack_lut  # noqa: E402
from test_gpu import test_image  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
SHADER = ROOT / "shaders" / "chancescale" / "chancescale_coef.hlsl"
ENTRIES = ("CSBase", "CSGrad", "CSApply")

# name: (dxc defines, filter pack, lut pack, use_lut, lut_scale or None)
VARIANTS = {
    "base":            ([], "f32", "f32", 1, None),
    "nolut":           ([], "f32", "f32", 0, None),
    "f4":              (["FILT_MODE=1"], "f4", "f32", 1, None),
    "bab":             (["FILT_MODE=2"], "f32", "f32", 1, None),
    "fhalf":           (["FILT_MODE=3"], "half", "f32", 1, None),
    "prefetch":        (["PREFETCH=1"], "f32", "f32", 1, None),
    "f4+prefetch":     (["FILT_MODE=1", "PREFETCH=1"], "f4", "f32", 1, None),
    "lhalf":           (["LUT_MODE=1"], "f32", "half", 1, None),
    "lint8":           (["LUT_MODE=2"], "f32", "int8", 1, None),
    "fhalf+prefetch":  (["FILT_MODE=3", "PREFETCH=1"], "half", "f32", 1, None),
    "fhalf+lhalf":     (["FILT_MODE=3", "LUT_MODE=1"], "half", "half", 1, None),
    "fhalf+lint8":     (["FILT_MODE=3", "LUT_MODE=2"], "half", "int8", 1, None),
    "f4+lint8":        (["FILT_MODE=1", "LUT_MODE=2"], "f4", "int8", 1, None),
    "f4+lhalf":        (["FILT_MODE=1", "LUT_MODE=1"], "f4", "half", 1, None),
}


def scene_frames():
    cache = pathlib.Path(tempfile.gettempdir()) / "cs_coef_frames.npz"
    if cache.exists():
        d = np.load(cache)
        return list(d["lr"]), list(d["truth"])
    from chancelm.framegen.scene_color import ColorScene, color_path
    from chancelm.upscale import downscale

    sc = ColorScene(h=360, w=640, seed=7)
    _, _, ang, pit, x, y = color_path(60, 20.0, seed=7)
    lrs, truths = [], []
    for idx in (15, 40, 55):
        big, _ = sc.render(x[idx], y[idx], ang[idx], idx / 20.0, hud=True, pitch=pit[idx])
        t = downscale(big, 2)
        truths.append(t)
        lrs.append(downscale(t, 2))
    np.savez(cache, lr=np.array(lrs), truth=np.array(truths))
    return lrs, truths


class Runner:
    def __init__(self, a, m):
        self.a, self.m = a, m
        ad = wgpu.gpu.request_adapter_sync(power_preference="high-performance")
        self.has_ts = "timestamp-query" in ad.features
        self.dev = ad.request_device_sync(required_features=["timestamp-query"] if self.has_ts else [])
        print("GPU:", self.dev.adapter.info["device"])
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.mods = {}

    def build(self, name):
        defs, fp, lp, use_lut, lscale = VARIANTS[name]
        dev, m = self.dev, self.m
        mods = {}
        for e in ENTRIES:
            cmd = [self.a.dxc, "-spirv", "-fspv-target-env=vulkan1.1", "-DCS_OUT_BUFFER", *[f"-D{d}" for d in defs],
                   "-T", "cs_6_6", "-E", e, str(SHADER), "-Fo", str(self.tmp / f"{name}_{e}.spv")]
            subprocess.run(cmd, check=True, capture_output=True, text=True)
            mods[e] = dev.create_shader_module(code=(self.tmp / f"{name}_{e}.spv").read_bytes())
        U = wgpu.BufferUsage
        fb = pack_filters(m.filters, fp)
        lb, sc = pack_lut(m.lut, lp, lscale)
        return mods, dev.create_buffer_with_data(data=fb, usage=U.STORAGE), dev.create_buffer_with_data(data=lb, usage=U.STORAGE), sc, use_lut, len(fb), len(lb)

    def setup_size(self, mods, fbuf, lbuf, sc, use_lut, w, h, lr):
        dev, m = self.dev, self.m
        U, S, T = wgpu.BufferUsage, wgpu.ShaderStage, wgpu.TextureUsage
        H, W = 2 * h, 2 * w
        se = list(m.str_edges) + [0.0] * (4 - len(m.str_edges))
        ce = list(m.coh_edges) + [0.0] * (4 - len(m.coh_edges))
        params = struct.pack("<8I4f4f2I2f4f", W, H, w, h, m.na, m.ns, m.nc, use_lut, *se, *ce,
                             len(m.str_edges), len(m.coh_edges), 255.0, 1.0 / 255.0, sc, 0, 0, 0)
        pbuf = dev.create_buffer_with_data(data=params, usage=U.UNIFORM)
        ycc = dev.create_buffer(size=H * W * 12, usage=U.STORAGE)
        jj = dev.create_buffer(size=H * W * 12, usage=U.STORAGE)
        tin = dev.create_texture(size=(w, h, 1), format="rgba32float", usage=T.TEXTURE_BINDING | T.COPY_DST)
        rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
        dev.queue.write_texture({"texture": tin}, rgba.tobytes(), {"bytes_per_row": w * 16, "rows_per_image": h}, (w, h, 1))
        obuf = dev.create_buffer(size=W * H * 16, usage=U.STORAGE | U.COPY_SRC)
        ent = lambda b, **k: {"binding": b, "visibility": S.COMPUTE, **k}  # noqa: E731
        layout = dev.create_bind_group_layout(entries=[
            ent(0, buffer={"type": "uniform"}),
            ent(1, texture={"sample_type": "unfilterable-float", "view_dimension": "2d"}),
            ent(2, buffer={"type": "storage"}), ent(3, buffer={"type": "storage"}),
            ent(4, buffer={"type": "read-only-storage"}), ent(5, buffer={"type": "read-only-storage"}),
            ent(6, buffer={"type": "storage"})])
        bgl = lambda b, buf: {"binding": b, "resource": {"buffer": buf, "offset": 0, "size": buf.size}}  # noqa: E731
        bg = dev.create_bind_group(layout=layout, entries=[
            {"binding": 0, "resource": {"buffer": pbuf, "offset": 0, "size": len(params)}},
            {"binding": 1, "resource": tin.create_view()}, bgl(2, ycc), bgl(3, jj), bgl(4, fbuf), bgl(5, lbuf), bgl(6, obuf)])
        pl = dev.create_pipeline_layout(bind_group_layouts=[layout])
        pipes = {e: dev.create_compute_pipeline(layout=pl, compute={"module": mods[e], "entry_point": e}) for e in ENTRIES}

        def record(enc, qs=None):
            for i, e in enumerate(ENTRIES):
                ts = {"query_set": qs, "beginning_of_pass_write_index": 2 * i, "end_of_pass_write_index": 2 * i + 1} if qs else None
                cp = enc.begin_compute_pass(timestamp_writes=ts) if ts else enc.begin_compute_pass()
                cp.set_pipeline(pipes[e]); cp.set_bind_group(0, bg)
                cp.dispatch_workgroups((W + 15) // 16, (H + 15) // 16, 1); cp.end()
        return record, obuf, W, H

    def run(self, setup):
        record, obuf, W, H = setup
        dev = self.dev
        enc = dev.create_command_encoder(); record(enc)
        rb = dev.create_buffer(size=W * H * 16, usage=wgpu.BufferUsage.COPY_DST | wgpu.BufferUsage.MAP_READ)
        enc.copy_buffer_to_buffer(obuf, 0, rb, 0, W * H * 16)
        dev.queue.submit([enc.finish()])
        rb.map_sync(wgpu.MapMode.READ)
        return np.frombuffer(rb.read_mapped(), np.float32).reshape(H, W, 4)[..., :3] * 255.0

    def bench(self, setup, frames=100):
        record = setup[0]
        dev, U = self.dev, wgpu.BufferUsage
        n3 = 2 * len(ENTRIES)
        for _ in range(10):
            e = dev.create_command_encoder(); record(e); dev.queue.submit([e.finish()])
        qs = dev.create_query_set(type="timestamp", count=n3)
        res = dev.create_buffer(size=n3 * 8, usage=U.QUERY_RESOLVE | U.COPY_SRC)
        rd = dev.create_buffer(size=n3 * 8, usage=U.COPY_DST | U.MAP_READ)
        tot = np.zeros(len(ENTRIES))
        for _ in range(frames):
            e = dev.create_command_encoder(); record(e, qs)
            e.resolve_query_set(qs, 0, n3, res, 0); e.copy_buffer_to_buffer(res, 0, rd, 0, n3 * 8)
            dev.queue.submit([e.finish()])
            rd.map_sync(wgpu.MapMode.READ)
            t = np.frombuffer(rd.read_mapped(), np.uint64).astype(np.float64); rd.unmap()
            tot += (t[1::2] - t[0::2]) / 1e6
        per = dev.queue.get_timestamp_period() if hasattr(dev.queue, "get_timestamp_period") else 1.0
        return tot / frames * per


def psnr(a, b):
    return 10 * np.log10(255.0**2 / np.mean((a - b) ** 2))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True)
    ap.add_argument("--model", required=True)
    ap.add_argument("--dxc", default="dxc")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--frames", type=int, default=100)
    ap.add_argument("--variants", default=",".join(VARIANTS))
    ap.add_argument("--out", help="write the table (markdown) to this file")
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    from chancelm.upscale import ChanceScale

    m = ChanceScale.load(a.model)
    lrs, truths = scene_frames()
    refs = [m.upscale(lr) for lr in lrs]
    ref_psnr = statistics.mean(psnr(r, t) for r, t in zip(refs, truths))
    ref_nolut = []
    lut, m.lut = m.lut, None
    ref_nolut = [m.upscale(lr) for lr in lrs]
    m.lut = lut
    nolut_psnr = statistics.mean(psnr(r, t) for r, t in zip(ref_nolut, truths))
    print(f"numpy reference PSNR on 3 scene frames: with table {ref_psnr:.3f} dB, without {nolut_psnr:.3f} dB")
    big = test_image(360, 640)
    r = Runner(a, m)
    rows, st = [], {}
    names = a.variants.split(",")
    for name in names:  # accuracy first, then timings interleaved over rounds so GPU load drift hits all alike
        mods, fb, lb, sc, use_lut, nfb, nlb = r.build(name)
        diffs, ps = [], []
        for lr, ref, ref_n, tr in zip(lrs, refs, ref_nolut, truths):
            setup = r.setup_size(mods, fb, lb, sc, use_lut, lr.shape[1], lr.shape[0], lr)
            got = r.run(setup)
            diffs.append(np.abs(got - (ref if use_lut else ref_n)).mean()); ps.append(psnr(got, tr))
        st[name] = dict(setup=r.setup_size(mods, fb, lb, sc, use_lut, 640, 360, big), runs=[], diff=np.mean(diffs), ps=ps, mb=(nfb + nlb) / 1e6)
    for _ in range(a.runs):
        for name in names:
            st[name]["runs"].append(r.bench(st[name]["setup"], a.frames))
    for name in names:
        d = st[name]
        apply_ms = statistics.median(x[2] for x in d["runs"])
        total_ms = statistics.median(x.sum() for x in d["runs"])
        rows.append((name, d["diff"], np.mean(d["ps"]), d["ps"], apply_ms, total_ms, d["mb"]))
        print(f"{name:14s} diff {d['diff']:.5f}  PSNR {np.mean(d['ps']):.3f} ({' '.join(f'{p:.2f}' for p in d['ps'])})  CSApply {apply_ms:.3f} ms  total {total_ms:.3f} ms  coef {d['mb']:.2f} MB", flush=True)
    if a.out:
        with open(a.out, "w") as f:
            f.write("| variant | mean abs diff vs numpy /255 | PSNR 3 frames mean (each) dB | CSApply ms | total ms (1280x720) | coef MB |\n|---|---|---|---|---|---|\n")
            for n, d, p, ps, ap_, t, mb in rows:
                f.write(f"| {n} | {d:.5f} | {p:.3f} ({', '.join(f'{x:.2f}' for x in ps)}) | {ap_:.3f} | {t:.3f} | {mb:.2f} |\n")


if __name__ == "__main__":
    main()
