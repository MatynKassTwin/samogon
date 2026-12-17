"""Run the ChanceScale HLSL passes on the GPU for one picture (functions copied/condensed from ../test_gpu.py).
Same bindings as chancescale.hlsl (cbuffer, input texture, two scratch buffers, filters, LUT, output)."""
import pathlib, struct, subprocess, tempfile
import numpy as np
import wgpu

ROOT = pathlib.Path(__file__).resolve().parents[3]
SHADER = ROOT / "shaders" / "chancescale" / "chancescale.hlsl"


def compile_spirv(dxc, entry, out, shader, defines=()):
    cmd = [dxc, "-spirv", "-fspv-target-env=vulkan1.1", "-DCS_OUT_BUFFER", *[f"-D{d}" for d in defines],
           "-T", "cs_6_6", "-E", entry, str(shader), "-Fo", str(out)]
    subprocess.run(cmd, check=True, capture_output=True, text=True)
    return pathlib.Path(out).read_bytes()


class GpuChanceScale:
    def __init__(self, model, dxc="dxc", shader=SHADER, entries="CSBase,CSGrad,CSApply", defines=()):
        """model: a loaded chancelm ChanceScale (scale 2, patch 7)."""
        m = self.m = model
        assert m.s == 2 and m.p == 7 and len(m.str_edges) <= 4 and len(m.coh_edges) <= 4
        ad = wgpu.gpu.request_adapter_sync(power_preference="high-performance")
        self.dev = dev = ad.request_device_sync()
        self.gpu_name = dev.adapter.info["device"]
        tmp = pathlib.Path(tempfile.mkdtemp())
        self.names = tuple(entries.split(","))
        self.mods = {e: dev.create_shader_module(code=compile_spirv(dxc, e, tmp / f"{e}.spv", pathlib.Path(shader), tuple(defines)))
                     for e in self.names}
        U, S = wgpu.BufferUsage, wgpu.ShaderStage
        self.filt = dev.create_buffer_with_data(data=m.filters.astype(np.float32).tobytes(), usage=U.STORAGE)
        lut = m.lut if m.lut is not None else np.zeros(4, np.float32)
        self.lbuf = dev.create_buffer_with_data(data=np.asarray(lut, np.float32).tobytes(), usage=U.STORAGE)
        ent = lambda b, **k: {"binding": b, "visibility": S.COMPUTE, **k}  # noqa: E731
        self.layout = dev.create_bind_group_layout(entries=[
            ent(0, buffer={"type": "uniform"}),
            ent(1, texture={"sample_type": "unfilterable-float", "view_dimension": "2d"}),
            ent(2, buffer={"type": "storage"}), ent(3, buffer={"type": "storage"}),
            ent(4, buffer={"type": "read-only-storage"}), ent(5, buffer={"type": "read-only-storage"}),
            ent(6, buffer={"type": "storage"})])
        pl = dev.create_pipeline_layout(bind_group_layouts=[self.layout])
        self.pipes = {e: dev.create_compute_pipeline(layout=pl, compute={"module": self.mods[e], "entry_point": e})
                      for e in self.names}

    def upscale(self, lr):
        """lr: (h, w, 3) float 0..255 -> (2h, 2w, 3) float 0..255 (not clipped)."""
        m, dev = self.m, self.dev
        U, T = wgpu.BufferUsage, wgpu.TextureUsage
        h, w = lr.shape[:2]; H, W = 2 * h, 2 * w
        se = list(m.str_edges) + [0.0] * (4 - len(m.str_edges))
        ce = list(m.coh_edges) + [0.0] * (4 - len(m.coh_edges))
        params = struct.pack("<8I4f4f2I2f", W, H, w, h, m.na, m.ns, m.nc, int(m.lut is not None),
                             *se, *ce, len(m.str_edges), len(m.coh_edges), 255.0, 1.0 / 255.0)
        pbuf = dev.create_buffer_with_data(data=params, usage=U.UNIFORM)
        ycc = dev.create_buffer(size=H * W * 12, usage=U.STORAGE)
        jj = dev.create_buffer(size=H * W * 12, usage=U.STORAGE)
        tin = dev.create_texture(size=(w, h, 1), format="rgba32float", usage=T.TEXTURE_BINDING | T.COPY_DST)
        rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
        dev.queue.write_texture({"texture": tin}, rgba.tobytes(), {"bytes_per_row": w * 16, "rows_per_image": h}, (w, h, 1))
        obuf = dev.create_buffer(size=W * H * 16, usage=U.STORAGE | U.COPY_SRC)
        buf = lambda b, x: {"binding": b, "resource": {"buffer": x, "offset": 0, "size": x.size}}  # noqa: E731
        bg = dev.create_bind_group(layout=self.layout, entries=[
            {"binding": 0, "resource": {"buffer": pbuf, "offset": 0, "size": len(params)}},
            {"binding": 1, "resource": tin.create_view()}, buf(2, ycc), buf(3, jj), buf(4, self.filt),
            buf(5, self.lbuf), buf(6, obuf)])
        enc = dev.create_command_encoder()
        for e in self.names:
            cp = enc.begin_compute_pass(); cp.set_pipeline(self.pipes[e]); cp.set_bind_group(0, bg)
            cp.dispatch_workgroups((W + 15) // 16, (H + 15) // 16, 1); cp.end()
        rb = dev.create_buffer(size=W * H * 16, usage=U.COPY_DST | U.MAP_READ)
        enc.copy_buffer_to_buffer(obuf, 0, rb, 0, W * H * 16)
        dev.queue.submit([enc.finish()])
        rb.map_sync(wgpu.MapMode.READ)
        out = np.frombuffer(rb.read_mapped(), np.float32).reshape(H, W, 4)[..., :3] * 255.0
        res = out.astype(np.float64).copy()
        for x in (pbuf, ycc, jj, obuf, rb): x.destroy()
        tin.destroy()
        return res
