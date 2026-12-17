"""Run the baseline upscalers (shaders/baselines/baselines.hlsl) on the GPU through dxc -spirv and wgpu.

Same style as tools/chancescale/test_gpu.py: input in an rgba32float texture, results in a float4 storage
buffer, per-pass GPU time from timestamp queries.
"""

import pathlib
import struct
import subprocess
import tempfile

import numpy as np
import wgpu

ROOT = pathlib.Path(__file__).resolve().parents[2]
SHADER = ROOT / "shaders" / "baselines" / "baselines.hlsl"
INC = ROOT / "shaders" / "baselines" / "ffx"

# method -> list of (entry, grid) ; grid "out" = OutW x OutH, "inrows" = OutW x InH
METHODS = {
    "bicubic": [("BicubicUp", "out")],
    "lanczos3": [("Lanczos3Up", "out")],
    "lanczos3_sep": [("Lanczos3H", "inrows"), ("Lanczos3V", "out")],
    "easu": [("FsrEasu", "out")],
    "fsr1": [("FsrEasu", "out"), ("FsrRcas", "out")],
}


def f2u(x: float) -> int:
    return struct.unpack("<I", struct.pack("<f", x))[0]


def easu_con(inw, inh, outw, outh):
    rx, ry = np.float32(1.0) / np.float32(inw), np.float32(1.0) / np.float32(inh)
    f = np.float32
    c0 = [f(inw) / f(outw), f(inh) / f(outh), f(0.5) * f(inw) / f(outw) - f(0.5), f(0.5) * f(inh) / f(outh) - f(0.5)]
    c1 = [rx, ry, rx, -ry]
    c2 = [-rx, f(2) * ry, rx, f(2) * ry]
    c3 = [f(0), f(4) * ry, f(0), f(0)]
    return [f2u(float(v)) for c in (c0, c1, c2, c3) for v in c]


class Runner:
    def __init__(self, dxc: str, sharpness: float = 0.2):
        self.dxc = dxc
        self.sharp = sharpness
        ad = wgpu.gpu.request_adapter_sync(power_preference="high-performance")
        self.has_ts = "timestamp-query" in ad.features
        self.dev = ad.request_device_sync(required_features=["timestamp-query"] if self.has_ts else [])
        self.name = self.dev.adapter.info["device"]
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.mods = {}

    def module(self, entry):
        if entry not in self.mods:
            out = self.tmp / f"{entry}.spv"
            subprocess.run([self.dxc, "-spirv", "-fspv-target-env=vulkan1.1", "-HV", "2018", "-T", "cs_6_6", "-E", entry,
                            "-I", str(INC), str(SHADER), "-Fo", str(out)], check=True, capture_output=True, text=True)
            self.mods[entry] = self.dev.create_shader_module(code=out.read_bytes())
        return self.mods[entry]

    def setup(self, method, lr, H, W):
        """lr: (h, w, 3) floats 0..255. Returns an object with record() and result()."""
        dev = self.dev
        h, w = lr.shape[:2]
        U, S, T = wgpu.BufferUsage, wgpu.ShaderStage, wgpu.TextureUsage
        sharp = np.float32(2.0) ** np.float32(-self.sharp)
        rcas = [f2u(float(sharp)), 0, 0, 0]  # y word is the packed-half copy, unused by the 32-bit path
        params = struct.pack("<4I4f20I", W, H, w, h, w / W, h / H, 0.0, 0.0, *easu_con(w, h, W, H), *rcas)
        pbuf = dev.create_buffer_with_data(data=params, usage=U.UNIFORM)
        tin = dev.create_texture(size=(w, h, 1), format="rgba32float", usage=T.TEXTURE_BINDING | T.COPY_DST)
        rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
        dev.queue.write_texture({"texture": tin}, rgba.tobytes(), {"bytes_per_row": w * 16, "rows_per_image": h}, (w, h, 1))
        mid = dev.create_buffer(size=W * H * 16, usage=U.STORAGE | U.COPY_SRC)
        obuf = dev.create_buffer(size=W * H * 16, usage=U.STORAGE | U.COPY_SRC)
        ent = lambda b, **k: {"binding": b, "visibility": S.COMPUTE, **k}  # noqa: E731
        layout = dev.create_bind_group_layout(entries=[
            ent(0, buffer={"type": "uniform"}),
            ent(1, texture={"sample_type": "unfilterable-float", "view_dimension": "2d"}),
            ent(2, buffer={"type": "storage"}),
            ent(3, buffer={"type": "storage"}),
        ])
        bg = dev.create_bind_group(layout=layout, entries=[
            {"binding": 0, "resource": {"buffer": pbuf, "offset": 0, "size": len(params)}},
            {"binding": 1, "resource": tin.create_view()},
            {"binding": 2, "resource": {"buffer": mid, "offset": 0, "size": mid.size}},
            {"binding": 3, "resource": {"buffer": obuf, "offset": 0, "size": obuf.size}},
        ])
        pl = dev.create_pipeline_layout(bind_group_layouts=[layout])
        passes = []
        for entry, grid in METHODS[method]:
            pipe = dev.create_compute_pipeline(layout=pl, compute={"module": self.module(entry), "entry_point": entry})
            gy = h if grid == "inrows" else H
            passes.append((entry, pipe, ((W + 15) // 16, (gy + 15) // 16)))

        def record(enc, qs=None):
            for i, (_, pipe, (gx, gy)) in enumerate(passes):
                ts = {"query_set": qs, "beginning_of_pass_write_index": 2 * i, "end_of_pass_write_index": 2 * i + 1} if qs else None
                cp = enc.begin_compute_pass(timestamp_writes=ts) if ts else enc.begin_compute_pass()
                cp.set_pipeline(pipe)
                cp.set_bind_group(0, bg)
                cp.dispatch_workgroups(gx, gy, 1)
                cp.end()

        return dict(record=record, obuf=mid if method == "easu" else obuf, names=[p[0] for p in passes], H=H, W=W)

    def upscale(self, method, lr, H, W):
        s = self.setup(method, lr, H, W)
        dev, U = self.dev, wgpu.BufferUsage
        enc = dev.create_command_encoder()
        s["record"](enc)
        rb = dev.create_buffer(size=W * H * 16, usage=U.COPY_DST | U.MAP_READ)
        enc.copy_buffer_to_buffer(s["obuf"], 0, rb, 0, W * H * 16)
        dev.queue.submit([enc.finish()])
        rb.map_sync(wgpu.MapMode.READ)
        return np.frombuffer(rb.read_mapped(), np.float32).reshape(H, W, 4)[..., :3].astype(np.float64) * 255.0

    def bench(self, method, lr, H, W, n=60):
        """Per-pass GPU time in ms (mean over n frames) and wall time per frame."""
        import time

        s = self.setup(method, lr, H, W)
        dev, U = self.dev, wgpu.BufferUsage
        k = len(s["names"])
        for _ in range(5):
            e = dev.create_command_encoder(); s["record"](e); dev.queue.submit([e.finish()])
        dev.queue.on_submitted_work_done_sync()
        t0 = time.perf_counter()
        for _ in range(n):
            e = dev.create_command_encoder(); s["record"](e); dev.queue.submit([e.finish()])
        dev.queue.on_submitted_work_done_sync()
        wall = (time.perf_counter() - t0) / n * 1000
        qs = dev.create_query_set(type="timestamp", count=2 * k)
        res = dev.create_buffer(size=2 * k * 8, usage=U.QUERY_RESOLVE | U.COPY_SRC)
        rd = dev.create_buffer(size=2 * k * 8, usage=U.COPY_DST | U.MAP_READ)
        tot = np.zeros(k)
        m = min(n, 30)
        for _ in range(m):
            e = dev.create_command_encoder(); s["record"](e, qs)
            e.resolve_query_set(qs, 0, 2 * k, res, 0)
            e.copy_buffer_to_buffer(res, 0, rd, 0, 2 * k * 8)
            dev.queue.submit([e.finish()])
            rd.map_sync(wgpu.MapMode.READ)
            t = np.frombuffer(rd.read_mapped(), np.uint64).astype(np.float64); rd.unmap()
            tot += (t[1::2] - t[0::2]) / 1e6
        period = dev.queue.get_timestamp_period() if hasattr(dev.queue, "get_timestamp_period") else 1.0
        return tot / m * period, wall
