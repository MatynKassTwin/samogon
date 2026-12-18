"""Run ChanceFrame's HLSL passes on the GPU (Vulkan: dxc -spirv, then wgpu) as a pipeline of dispatches.

A pass is (entry, six buffers u0..u5, constants, thread groups). Buffers are float32 RWStructuredBuffers.
Used by test_gpu.py; the engine would record the same dispatches on its D3D12 list.
"""

import pathlib
import struct
import subprocess
import tempfile

import numpy as np
import wgpu

ROOT = pathlib.Path(__file__).resolve().parents[2]
SHADER_DIR = ROOT / "shaders" / "chanceframe"
U, S = wgpu.BufferUsage, wgpu.ShaderStage

# the cbuffer of chanceframe.hlsl, in order
CB_FIELDS = (
    ("H", "I"), ("W", "I"), ("BS", "I"), ("R", "i"), ("LAM", "f"), ("FIRST", "I"), ("PH", "I"), ("PW", "I"),
    ("SUB", "I"), ("WIN", "I"), ("TURN", "I"), ("MOVED", "I"), ("ANG", "f"), ("DY", "f"), ("F", "f"), ("PART", "f"),
    ("TOL", "f"), ("NEED", "I"), ("RAD", "I"), ("FS", "f"), ("ITER", "I"), ("STRIDE", "I"), ("FRAC", "f"), ("PAD0", "I"),
)  # fmt: skip
CB_FMT = "<" + "".join(t for _, t in CB_FIELDS)
CB_SIZE = struct.calcsize(CB_FMT)
assert CB_SIZE == 96


def pack_cb(**kw) -> bytes:
    return struct.pack(CB_FMT, *[kw.get(n, 0) for n, _ in CB_FIELDS])


class Dev:
    def __init__(self, dxc: str):
        self.dxc = dxc
        ad = wgpu.gpu.request_adapter_sync(power_preference="high-performance")
        self.has_ts = "timestamp-query" in ad.features
        self.dev = ad.request_device_sync(required_features=["timestamp-query"] if self.has_ts else [])
        self.name = self.dev.adapter.info["device"]
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.mods, self.pipes = {}, {}
        ent = lambda b, **k: {"binding": b, "visibility": S.COMPUTE, **k}  # noqa: E731
        self.layout = self.dev.create_bind_group_layout(
            entries=[ent(0, buffer={"type": "uniform"})] + [ent(1 + i, buffer={"type": "storage"}) for i in range(6)]
        )
        self.pl = self.dev.create_pipeline_layout(bind_group_layouts=[self.layout])
        self.dummies = [self.dev.create_buffer(size=64, usage=U.STORAGE) for _ in range(6)]

    def buffer(self, floats: int, readback: bool = True):
        return self.dev.create_buffer(size=max(floats, 1) * 4, usage=U.STORAGE | U.COPY_SRC | U.COPY_DST)

    def pipe(self, shader: pathlib.Path, entry: str, defines=()):
        key = (str(shader), entry, tuple(defines))
        if key not in self.pipes:
            out = self.tmp / f"{len(self.pipes)}_{entry}.spv"
            cmd = [self.dxc, "-spirv", "-fspv-target-env=vulkan1.1", "-fvk-u-shift", "1", "0", "-fvk-b-shift", "0", "0",
                   *[f"-D{d}" for d in defines], "-T", "cs_6_6", "-E", entry, str(shader), "-Fo", str(out)]  # fmt: skip
            subprocess.run(cmd, check=True, capture_output=True, text=True)
            mod = self.dev.create_shader_module(code=out.read_bytes())
            self.pipes[key] = self.dev.create_compute_pipeline(layout=self.pl, compute={"module": mod, "entry_point": entry})
        return self.pipes[key]

    def write(self, buf, arr: np.ndarray):
        self.dev.queue.write_buffer(buf, 0, np.ascontiguousarray(arr, np.float32).tobytes())

    def read(self, buf, floats: int) -> np.ndarray:
        rb = self.dev.create_buffer(size=floats * 4, usage=U.COPY_DST | U.MAP_READ)
        enc = self.dev.create_command_encoder()
        enc.copy_buffer_to_buffer(buf, 0, rb, 0, floats * 4)
        self.dev.queue.submit([enc.finish()])
        rb.map_sync(wgpu.MapMode.READ)
        out = np.frombuffer(rb.read_mapped(), np.float32).copy()
        rb.unmap()
        return out


class Pass:
    def __init__(self, dev: Dev, shader, entry, bufs, groups, defines=(), **cb):
        self.dev, self.entry, self.groups, self.cb = dev, entry, groups, dict(cb)
        self.pipe = dev.pipe(pathlib.Path(shader), entry, defines)
        self.ubuf = dev.dev.create_buffer(size=CB_SIZE, usage=U.UNIFORM | U.COPY_DST)
        slots = list(bufs) + [None] * (6 - len(bufs))
        entries = [{"binding": 0, "resource": {"buffer": self.ubuf, "offset": 0, "size": CB_SIZE}}]
        for i, b in enumerate(slots):
            b = dev.dummies[i] if b is None else b
            entries.append({"binding": 1 + i, "resource": {"buffer": b, "offset": 0, "size": b.size}})
        self.bg = dev.dev.create_bind_group(layout=dev.layout, entries=entries)
        self.push()

    def push(self):
        self.dev.dev.queue.write_buffer(self.ubuf, 0, pack_cb(**self.cb))


class Plan:
    """A list of passes recorded into one command buffer per frame."""

    def __init__(self, dev: Dev):
        self.dev, self.passes = dev, []

    def add(self, *a, **k) -> Pass:
        p = Pass(self.dev, *a, **k)
        self.passes.append(p)
        return p

    def record(self, enc, qs=None):
        for i, p in enumerate(self.passes):
            ts = {"query_set": qs, "beginning_of_pass_write_index": 2 * i, "end_of_pass_write_index": 2 * i + 1} if qs else None
            cp = enc.begin_compute_pass(timestamp_writes=ts) if ts else enc.begin_compute_pass()
            cp.set_pipeline(p.pipe)
            cp.set_bind_group(0, p.bg)
            cp.dispatch_workgroups(*p.groups)
            cp.end()

    def run(self):
        enc = self.dev.dev.create_command_encoder()
        self.record(enc)
        self.dev.dev.queue.submit([enc.finish()])

    def wait(self):
        self.dev.dev.queue.on_submitted_work_done_sync()

    def timed(self, n=10) -> dict:
        """Mean GPU ms per entry name (timestamp queries), over n runs; {} if the card has none."""
        d = self.dev
        if not d.has_ts:
            return {}
        k = 2 * len(self.passes)
        qs = d.dev.create_query_set(type="timestamp", count=k)
        res = d.dev.create_buffer(size=k * 8, usage=U.QUERY_RESOLVE | U.COPY_SRC)
        rd = d.dev.create_buffer(size=k * 8, usage=U.COPY_DST | U.MAP_READ)
        tot = np.zeros(len(self.passes))
        for _ in range(n):
            e = d.dev.create_command_encoder()
            self.record(e, qs)
            e.resolve_query_set(qs, 0, k, res, 0)
            e.copy_buffer_to_buffer(res, 0, rd, 0, k * 8)
            d.dev.queue.submit([e.finish()])
            rd.map_sync(wgpu.MapMode.READ)
            t = np.frombuffer(rd.read_mapped(), np.uint64).astype(np.float64)
            rd.unmap()
            tot += (t[1::2] - t[0::2]) / 1e6
        period = d.dev.queue.get_timestamp_period() if hasattr(d.dev.queue, "get_timestamp_period") else 1.0
        tot = tot / n * period
        out = {}
        for p, v in zip(self.passes, tot):
            out[p.entry] = out.get(p.entry, 0.0) + float(v)
        return out

    def wall(self, n=20) -> float:
        for _ in range(3):
            self.run()
        self.wait()
        import time

        t0 = time.perf_counter()
        for _ in range(n):
            self.run()
        self.wait()
        return (time.perf_counter() - t0) / n * 1000
